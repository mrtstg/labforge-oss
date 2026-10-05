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
{-# LANGUAGE DataKinds         #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards   #-}
{-# LANGUAGE TemplateHaskell   #-}
{-# LANGUAGE TupleSections     #-}
{-# LANGUAGE TypeOperators     #-}
module Api.Cluster
  ( clusterServer
  ) where

import           Api
import           Api.BaseUrl
import           Api.Keycloak.Models
import           Api.Keycloak.Models.Introspect      (IntrospectResponse (..))
import           Api.Keycloak.Utils
import           Auth.Token
import           Cluster.Models.Node
import           Cluster.Schema
import           Config
import           Control.Monad.Catch
import           Control.Monad.IO.Class
import           Control.Monad.Logger
import           Control.Monad.Reader
import           Data.Aeson
import           Data.Either
import           Data.List                           (find, intercalate, sortOn)
import qualified Data.Map                            as M
import           Data.Maybe
import           Data.Text                           (Text)
import qualified Data.Text                           as T
import           Database
import           Database.Persist
import qualified Deployment.Client                   as D
import           Models.JSONError
import           Proxmox.Client
import           Proxmox.Deploy.Models.Config
import           Proxmox.Deploy.Models.Config.Deploy
import           Proxmox.Deploy.Ssl
import           Proxmox.Models
import           Proxmox.Models.Cluster
import           Proxmox.Models.Node                 (ProxmoxNode)
import qualified Proxmox.Models.Node                 as Node
import           Proxmox.Models.VM
import           Proxmox.Retry
import           Proxmox.Schema
import           Servant
import           Servant.Client
import           Service.Environment

measureNode :: ProxmoxNode -> Float
measureNode (Node.ProxmoxNode { Node.nodeCPU = Just cpu, Node.nodeMemory = Just mem, Node.nodeMaxMemory = Just maxMem }) = do
  (cpu + (fromIntegral mem / fromIntegral maxMem)) / 2
measureNode _ = 1

returnFirstAvailable :: [ClusterNode] -> AppT (Maybe ClusterNode)
returnFirstAvailable [] = pure Nothing
returnFirstAvailable (n@(ClusterNode { .. }):nodes) = do
  proxmoxUrl <- (liftIO . tryParseUrl) (T.unpack nodeApiUrl)
  case proxmoxUrl of
    (Left _) -> returnFirstAvailable nodes
    (Right url) -> do
      mgr <- (liftIO . createProxmoxManager) (DeployConfig {deployVMs=[], deployTemplates=[], deployParameters=DeployParams {deployUrl=nodeApiUrl, deployToken=Just nodeApiToken, deployStartVMID=0, deployIgnoreSSL=nodeIgnoreSSL, deployNodeName=nodeName}, deployNetworks=[], deployAgent=Nothing})
      let state = ProxmoxState url mgr
      versionReply <- (liftIO . runProxmoxClient' state) getVersion
      case versionReply of
        (Left e) -> do
          $(logError) $ "Error response from " <> nodeName <> ":" <> (T.pack . show) e
          returnFirstAvailable nodes
        (Right _) -> (pure . Just) n

accessCheck :: BearerWrapper -> AppT IntrospectResponse
accessCheck (BearerWrapper token) = requireRealmRoles token ["cluster-admin"]

getPagedNodes :: BearerWrapper -> Maybe Int -> AppT (PagedResponse [ClusterNode])
getPagedNodes token pageN = do
  _ <- accessCheck token
  let page = max 1 (fromMaybe 1 pageN)
  let pageSize = 15
  let filters = [OffsetBy ((page - 1) * pageSize), LimitTo pageSize]
  totalNodes <- runDB $ count ([] :: [Filter DeployNode])
  clusters <- runDB $ selectList ([] :: [Filter DeployNode]) filters
  return $ PagedResponse
    { responseTotal=totalNodes
    , responsePageSize=pageSize
    , responseObjects=map (\(Entity _ d) -> deployNodeData d) clusters
    }

getNodeByName :: Text -> BearerWrapper -> AppT ClusterNode
getNodeByName nodeName token = do
  _ <- accessCheck token
  node' <- runDB $ selectFirst [ DeployNodeName ==. nodeName ] []
  case node' of
    Nothing -> sendJSONError err404 (JSONError "notFound" "Node not found" Null)
    (Just (Entity _ node)) -> do
      return $ deployNodeData node

deleteNode :: Text -> BearerWrapper -> AppT ()
deleteNode nodeName token = do
  _ <- accessCheck token
  nodeExists <- runDB $ exists [ DeployNodeName ==. nodeName ]
  if not nodeExists then sendJSONError err404 (JSONError "notFound" "Node not found" Null) else do
    runDB $ deleteWhere [ DeployNodeName ==. nodeName ]
    pure ()

-- TODO: validation
createNode :: ClusterNode -> BearerWrapper -> AppT ()
createNode nodeData token = do
  _ <- accessCheck token
  let name = nodeName nodeData
  nameTaken <- runDB $ exists [ DeployNodeName ==. name ]
  if nameTaken then sendJSONError err400 (JSONError "nameTaken" "Node name is taken" Null) else do
    parseUrlRes <- mapM (liftIO . tryParseUrl . T.unpack) [nodeApiUrl nodeData]
    case sequence parseUrlRes of
      (Left _) -> sendJSONError err400 (JSONError "badUrl" "Node url is invalid" Null)
      (Right _) -> do
        _ <- runDB $ insert (DeployNode name nodeData)
        pure ()

lookupVM :: Int -> BearerWrapper -> AppT String
lookupVM vmid (BearerWrapper token) = do
  _ <- requireRealmRoles token ["websockify-service"]
  allNodes <- runDB $ selectList ([] :: [Filter DeployNode]) []
  r <- returnFirstAvailable (map (\(Entity _ d) -> deployNodeData d) allNodes)
  case r of
    Nothing -> sendJSONError err500 (JSONError "noAvailableNodes" "No nodes available!" Null)
    (Just (ClusterNode { nodeName = nodeName',.. })) -> do
      mgr <- (liftIO . createProxmoxManager) (DeployConfig {deployVMs=[], deployTemplates=[], deployParameters=DeployParams {deployUrl=nodeApiUrl, deployToken=Just nodeApiToken, deployStartVMID=0, deployIgnoreSSL=nodeIgnoreSSL, deployNodeName=nodeName'}, deployNetworks=[], deployAgent=Nothing})
      nodeUrl <- liftIO $ parseBaseUrl (T.unpack nodeApiUrl)
      let state = ProxmoxState nodeUrl mgr
      resp <- defaultRetryClient' state getClusterVMs
      case resp of
        (Left e) -> do
          $(logError) $ "Failure response during getting cluster VMs: " <> (T.pack . show) e
          sendJSONError err500 (JSONError "noAvailableNodes" "Error response from node" Null)
        (Right resources) -> do
          case find (\x -> isQEMUResource x && ((==) vmid . resourceVMID) x) resources of
            (Just (QEMUResource { resourceStatus = status, resourceNode = node })) ->
              case status of
                VMRunning -> pure (T.unpack node)
                _ -> do
                  $(logError) $ T.pack $ "lookupVM " <> show vmid <> ": found but not running (status=" <> show status <> ")"
                  sendJSONError err404 (JSONError "notFound" "VM not running" Null)
            _ -> do
              $(logError) $ T.pack $ "lookupVM " <> show vmid <> ": not found in cluster resources"
              sendJSONError err404 (JSONError "notFound" "VM not found" Null)

getDeployNode :: BearerWrapper -> AppT ClusterNode
getDeployNode token = do
  _ <- accessCheck token
  allNodes <- runDB $ selectList ([] :: [Filter DeployNode]) []
  r <- returnFirstAvailable (map (\(Entity _ d) -> deployNodeData d) allNodes)
  case r of
    Nothing -> sendJSONError err500 (JSONError "noAvailableNodes" "No nodes available!" Null)
    (Just (ClusterNode { nodeName = nodeName',.. })) -> do
      mgr <- (liftIO . createProxmoxManager) (DeployConfig {deployVMs=[], deployTemplates=[], deployParameters=DeployParams {deployUrl=nodeApiUrl, deployToken=Just nodeApiToken, deployStartVMID=0, deployIgnoreSSL=nodeIgnoreSSL, deployNodeName=nodeName'}, deployNetworks=[], deployAgent=Nothing})
      nodeUrl <- liftIO $ parseBaseUrl (T.unpack nodeApiUrl)
      let state = ProxmoxState nodeUrl mgr
      resp <- defaultRetryClient' state getActiveNodes
      case resp of
        (Left e) -> do
          $(logError) $ "Failure response during getting deploy node: " <> (T.pack . show) e
          sendJSONError err500 (JSONError "noAvailableNodes" "Error response from node" Null)
        (Right nodes) -> do
          deploymentEnv <- asks $ getEnvFor DeploymentService
          undeployedMap <- withTokenVariable'' $ \t -> do
            defaultRetryClientC deploymentEnv (D.getUndeployedVMAmount (BearerWrapper t))
          nodeVMAmount <- traverse (\x -> defaultRetryClient' state ((getNodeVMs . T.pack . Node.nodeName) x >>= \(ProxmoxResponse vms _) -> pure (T.pack . Node.nodeName $ x, length (filter (not . vmTemplate) vms) + fromMaybe 0 (M.lookup (T.pack . Node.nodeName $ x) undeployedMap)))) nodes
          let nodeAmountMap = M.fromList $ map (fromRight ("", 0)) nodeVMAmount
          let totalNodes = sum $ map (snd . fromRight ("", 0)) nodeVMAmount
          let nodeMetrics = sortOn snd $ map (\x -> (x,) $ measureNode x + ((fromIntegral .  fromMaybe totalNodes) (M.lookup (T.pack . Node.nodeName $ x) nodeAmountMap)) / fromIntegral totalNodes) nodes
          let nodesList = map entityVal allNodes
          let nodesNamesList = map (T.unpack . Database.deployNodeName) nodesList
          case find ((`elem` nodesNamesList) . Node.nodeName . fst) nodeMetrics of
            Nothing -> do
              sendJSONError err500 (JSONError "noAvailableNodes" "No nodes available: suggested deploy node, but cant find node by name!" Null)
            (Just (Node.ProxmoxNode { .. }, v)) -> do
              $(logInfo) $ T.pack $ "Chosen " <> nodeName <> " with value " <> show v
              case find ((== nodeName) . T.unpack . Database.deployNodeName) nodesList of
                Nothing -> sendJSONError err500 (JSONError "noAvailableNodes" "No nodes available!" Null)
                (Just n) -> pure (deployNodeData n)

clusterServer :: ServerT ClusterManagerAPI AppT
clusterServer = getPagedNodes
  :<|> getNodeByName
  :<|> createNode
  :<|> deleteNode
  :<|> getDeployNode
  :<|> lookupVM
