{- Copyright (C) 2025 Ilya Zamaratskikh

This program is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program; if not, see <http://www.gnu.org/licenses>. -}
{-# LANGUAGE OverloadedStrings   #-}
{-# LANGUAGE RecordWildCards     #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TemplateHaskell     #-}
module Handler.Utils
  ( setDeploymentInstanceStatus
  , unpackError
  , sendLogRequest
  , deployTransaction
  , processMask
  , createMaskFunction
  , sendLogMessage
  , getNodeProxmoxState
  ) where

import           Api.BaseUrl
import           Api.Keycloak.Models
import           Api.Keycloak.Token
import           Api.Retry
import           Cluster.Client
import           Cluster.Models.Node
import           Config
import           Control.Monad.Except
import           Control.Monad.Logger
import           Control.Monad.Reader
import           Control.Monad.State
import qualified Data.ByteString.Char8                    as BS
import           Data.Functor                             ((<&>))
import qualified Data.Map                                 as M
import           Data.Maybe
import           Data.Text                                (Text)
import qualified Data.Text                                as T
import           Deployment.Client
import qualified Deployment.Client                        as D
import           Deployment.Models.Deployment
import           Jobservice.Models
import           Loki.Client
import           Loki.Models.Log
import           Network.HTTP.Types
import qualified Proxmox.Client                           as P
import           Proxmox.Deploy.Models.Config
import           Proxmox.Deploy.Models.Config.Deploy
import           Proxmox.Deploy.Models.Config.DeployAgent
import           Proxmox.Deploy.Models.Config.Network
import           Proxmox.Deploy.Models.Config.Template
import           Proxmox.Deploy.Models.Config.VM
import           Proxmox.Deploy.Models.Transaction
import           Proxmox.Deploy.Ssl
import           Proxmox.Deploy.Transaction
import           Proxmox.Deploy.Types
import           Proxmox.Models
import           Proxmox.Models.Snapshot
import           Proxmox.Models.Storage
import           Proxmox.Schema
import           Servant                                  (NoContent (NoContent))
import           Servant.Client
import           Service.Environment
import           Utils.Time

createMaskFunction :: [Text] -> Text -> (ConfigVM -> Bool)
createMaskFunction vmNames mask = flip elem maskList . T.pack . configVMName where
  maskList = processMask vmNames mask

processMask :: [Text] -> Text -> [Text]
processMask vmNames "" = vmNames
processMask vmNames "*" = vmNames
processMask vmNames mask = do
  let maskParts = T.splitOn " " mask
  let negativeFilters = filter (\v -> T.isPrefixOf "!" v && v `notElem` vmNames) maskParts
  let hasNegativeFilters = not . null $ negativeFilters
  if hasNegativeFilters then do
    let negativeNames = map T.tail negativeFilters
    filter (`notElem` negativeNames) vmNames
  else filter (`elem` maskParts) vmNames

unpackError :: Either String (Either ClientError a) -> (String -> AppT (Maybe a)) -> AppT (Maybe a)
unpackError (Left tokenError) handler          = handler tokenError
unpackError (Right (Left clientError)) handler = handler . show $ clientError
unpackError (Right (Right res)) _              = (pure . pure) res

getNodeProxmoxState :: Text -> AppT (Either String ProxmoxState)
getNodeProxmoxState nodeName = do
  clusterEnv <- asks $ getEnvFor ClusterManager
  clusterInfo' <- withTokenVariable $ \t -> defaultRetryClientC clusterEnv $ getNodeByName nodeName (BearerWrapper t)
  case clusterInfo' of
    (Left tokenE) -> pure (Left $ "Token error: " <> tokenE)
    (Right (Left clientE)) -> pure (Left $ "Cluster manager error: " <> show clientE)
    (Right (Right clusterInfo)) -> do
      mgr <- liftIO $ createProxmoxManagerRaw (Just $ nodeApiToken clusterInfo) (nodeIgnoreSSL clusterInfo)
      let url = T.unpack . nodeApiUrl $ clusterInfo
      nodeUrl' <- liftIO $ tryParseUrl url
      case nodeUrl' of
        (Left _) -> pure (Left $ "Failed to parse node URL: " <> url)
        (Right nodeUrl) -> do
          (pure . pure) $ ProxmoxState nodeUrl mgr

deployTransaction :: [TransactionStage] -> Text -> DeployConfig -> AppT (Maybe (TransactionData, TransactionState))
deployTransaction stages deploymentKey deployConfig@(DeployConfig { deployParameters = DeployParams {deployNodeName=nodeName} }) = do
  cfg <- ask
  state' <- getNodeProxmoxState nodeName
  case state' of
    (Left e) -> do
      $(logError) $ T.pack e
      pure Nothing
    (Right state) -> do
      planState <- defaultInMemoryState Deploy state (sendLogRequest deploymentKey cfg) deployConfig
      v <- liftIO $ runProxmoxClient' state $ do
        a <- P.getBridgeNodeNetworks nodeName
        (ProxmoxResponse b _) <- P.getSDNZones
        (ProxmoxResponse c _) <- P.getSDNNetworks Nothing
        d <- P.getNodeStorage nodeName defaultProxmoxStorageFilter
        e <- P.getActiveNodesVMMap
        pure (a, b, c, d, e)
      case v of
        (Left e) -> do
          $(logError) $ "Failed to get PVE data: " <> (T.pack . show) e
          pure Nothing
        (Right (a, b, c, d, e)) -> do
          planRes <- liftIO $ planTransactionActions stages a b c d e planState
          case planRes of
            (Left e) -> do
              $(logError) $ "Failed to plan transaction: " <> (T.pack . show) e
              pure Nothing
            (Right actions) -> do
              $(logDebug) $ "Generated actions: " <> (T.pack . show) actions
              result <- (liftIO . runExceptT) $ (runStateT (unTransaction executeTransaction) (planState { transactionActions = actions }))
              case result of
                (Left e) -> do
                  $(logError) $ "Failed to run transaction: " <> (T.pack . show) e
                  pure Nothing
                (Right r) -> do
                  pure (Just r)

sendLogMessage :: LokiLogLevel -> Text -> Text -> AppT ()
sendLogMessage logLevel deploymentId logMsg = do
  logTimeNano <- getUnixIntTimeNano
  lokiEnv <- asks $ getEnvFor Loki
  let streamMap :: M.Map Text Text = M.fromList [("job", "deployment-log"), ("service_name", "jobservice")]
  let logValues :: M.Map Text Text = M.fromList [("level", (T.pack . show) logLevel), ("deployment_id", deploymentId)]
  logRes <- defaultRetryClientC lokiEnv $ sendLokiLogStream [LokiLogStream streamMap [LokiLogRecord logTimeNano logMsg (Just logValues)]]
  case logRes of
    Right NoContent -> pure ()
    Left e -> $(logError) $ "Loki send log error: " <> (T.pack . show) e

sendLogRequest :: Text -> Config -> Loc -> LogSource -> LogLevel -> LogStr -> IO ()
sendLogRequest deploymentId cfg loc src lvl msg = appTIO f cfg where
  level = case lvl of
    LevelInfo    -> Info
    LevelWarn    -> Warn
    LevelDebug   -> Debug
    LevelError   -> Error
    LevelOther _ -> Info
  f :: AppT ()
  f = do
    let logMsg = T.pack . BS.unpack $ fromLogStr msg
    if T.null logMsg then pure () else do
      liftIO $ defaultLogF loc src lvl msg
      sendLogMessage level deploymentId logMsg

setDeploymentInstanceStatus :: JobserviceMessageMeta -> DeploymentStatus -> AppT (Either String ())
setDeploymentInstanceStatus (JobserviceMessageMeta { deploymentId = dId, Jobservice.Models.templateId = tId, .. }) status = do
  deploymentEnv <- asks $ getEnvFor DeploymentService
  res <- withTokenVariable $ \token -> do
    let retry = if status == Failed then defaultRetryClientC else defaultRetryClient
    retry deploymentEnv (patchDeploymentInstance dId
      (DeploymentPatch {patchInstanceVMLinks=Nothing, patchInstanceState=Just status, patchInstanceNetworkMap=Nothing, patchInstanceDeployConfig=Nothing, patchInstanceCriterions=Nothing}) (BearerWrapper token))
  case res of
    (Left tokenError)          -> pure $ Left tokenError
    (Right (Left (FailureResponse _ response)))
      | status == Failed && responseStatusCode response == status404 -> pure $ Right ()
    (Right (Left clientError)) -> (pure . Left . show) clientError
    (Right (Right ()))         -> (pure . pure) ()
