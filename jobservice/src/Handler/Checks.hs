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
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards   #-}
{-# LANGUAGE TemplateHaskell   #-}
module Handler.Checks (jobserviceRunChecks) where

import           Api.Keycloak.Models
import           Api.Keycloak.Token
import           Api.Retry
import           Config
import           Control.Exception                 (throwIO)
import           Control.Monad.Logger
import           Control.Monad.Reader
import           Data.Bifunctor
import qualified Data.Map                          as M
import           Data.Maybe
import           Data.Text                         (Text)
import qualified Data.Text                         as T
import qualified Deployment.Client                 as D
import           Deployment.Models.Deployment
import           Handler.Utils
import           Jobservice.Models
import           Proxmox.Deploy.Models.Config
import           Proxmox.Deploy.Models.Config.VM
import           Proxmox.Deploy.Models.Transaction
import           Proxmox.Deploy.Types
import           Proxmox.Models.Agent
import           Proxmox.Models.Snapshot
import           Service.Environment

defaultErrorFallback :: JobserviceMessageMeta -> String -> AppT (Maybe a)
defaultErrorFallback (JobserviceMessageMeta { .. }) err = do
  $(logError) $ "[" <> deploymentId <> "]" <> T.pack err
  liftIO $ throwIO $ userError err

f :: (String, DeploymentCriterion) -> M.Map String ProxmoxExecResponse -> DeploymentCriterionResult
f (k, DeploymentCriterion { .. }) results = case M.lookup k results of
  Nothing -> DeploymentCriterionResult {deploymentCriterionResultName=deploymentCriterionName, deploymentCriterionResult=ProxmoxExecResponse {execStdoutCropped=False, execStdout=Nothing, execStderrCropped=False, execStderr=Nothing, execSignal=Nothing, execExited=True, execExitcode=Just (-1)}}
  Just e@(ProxmoxExecResponse {}) -> DeploymentCriterionResult {deploymentCriterionResultName=deploymentCriterionName, deploymentCriterionResult=e}

jobserviceRunChecks :: JobserviceMessageMeta -> AppT ()
jobserviceRunChecks m@(JobserviceMessageMeta { .. }) = do
  $(logInfo) $ "Running checks for instance " <> (T.pack . show) deploymentId
  deploymentEnv <- asks $ getEnvFor DeploymentService
  instance'' <- withTokenVariable $ \t -> do
    defaultRetryClient deploymentEnv $ D.getDeploymentInstance deploymentId (BearerWrapper t)
  instance' <- unpackError instance'' (defaultErrorFallback m)
  case instance' of
    Nothing -> pure ()
    (Just (DeploymentInstance { .. })) -> do
      case instanceDeployConfig of
        Nothing -> do
          liftIO $ throwIO $ userError "Deployment config is not set"
        (Just deployConfig@(DeployConfig { deployVMs = vms })) -> do
          template'' <- withTokenVariable $ \t -> do
            defaultRetryClient deploymentEnv $ D.getDeploymentTemplate instanceOf (BearerWrapper t)
          template' <- unpackError template'' (defaultErrorFallback m)
          case template' of
            Nothing -> pure ()
            (Just (DeploymentTemplate { .. })) -> do
              case templateCriterions of
                [] -> pure ()
                criterions -> do
                  let criterionsList = zipWith (curry (first show)) [1..] criterions
                  let actions = concatMap (\(k, DeploymentCriterion { .. }) -> [FileExists (T.unpack deploymentCriterionRunOn) (ProxmoxFileWriteRequest {filePath="/tmp/check" <> k <> ".sh", fileEncode=False, fileContent=deploymentCriterionScript}), CommandExecuted (T.unpack deploymentCriterionRunOn) (TransactionCommand {commandStdin="", commandArgs=[T.unpack deploymentCriterionRunPath, "/tmp/check" <> k <> ".sh"], commandId=Just k}), CommandExecuted (T.unpack deploymentCriterionRunOn) (TransactionCommand {commandId=Nothing, commandArgs=["rm", "-f", "/tmp/check" <> k <> ".sh"], commandStdin=""})]) criterionsList
                  result <- deployTransaction actions deploymentId deployConfig
                  case result of
                    Nothing -> do
                      liftIO $ throwIO $ userError "Check transaction failed"
                    (Just (TransactionData {transactionCommandResults=results}, _)) -> do
                      let res = map (`f` results) criterionsList
                      let patch = DeploymentPatch {patchInstanceVMLinks=Nothing, patchInstanceState=Nothing, patchInstanceNetworkMap=Nothing, patchInstanceDeployConfig=Nothing, patchInstanceCriterions=Just res}
                      patchRes <- withTokenVariable $ \t ->
                        defaultRetryClientC deploymentEnv (D.patchDeploymentInstance deploymentId patch (BearerWrapper t))
                      _ <- unpackError patchRes (defaultErrorFallback m)
                      pure ()
