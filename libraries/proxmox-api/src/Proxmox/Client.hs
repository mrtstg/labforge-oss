{-# LANGUAGE DataKinds          #-}
{-# LANGUAGE DeriveGeneric      #-}
{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings  #-}
{-# LANGUAGE RecordWildCards    #-}
{-# LANGUAGE TypeOperators      #-}
module Proxmox.Client
  ( getVersion
  , getVMConfig
  , getNodeVMs
  , getNodeVMsMap
  , getNodeNetworks
  , getBridgeNodeNetworks
  , getSDNZones
  , getSDNNetworks
  , getNodes
  , getActiveNodes
  , getActiveNodesVMMap
  , startVM
  , stopVM
  , getVMPower
  , deleteVM
  , deleteVM'
  , cloneVM
  , getActiveNodeVMNodeMap
  , createSDNNetwork
  , applySDNSettings
  , deleteSDNNetwork
  , putVMConfig
  , deleteVMConfig
  , getNodeStorage
  , getVMSnapshots
  , deleteVMSnapshot
  , rollbackVM
  , createSnapshot
  , getNodeTasks'
  , getActiveNodeTasks
  , getStorageContent
  , allocateStorageContent
  , asyncPutVMConfig
  , getNodesVMMap
  , applyNodeNetworks
  , deleteNodeInterface
  , createNodeInterface
  , getClusterResources
  , getClusterVMs -- TODO: add more cluster filters
  , getAgentInfo
  , postAgentExec
  , getAgentExec
  , postAgentFile
  , waitAgentExec
  ) where


import           Control.Concurrent
import           Control.Monad.Except      (throwError)
import           Control.Monad.IO.Class    (liftIO)
import           Control.Monad.Reader      (ask)
import           Data.Aeson
import qualified Data.ByteString.Char8     as BS
import           Data.Either
import           Data.List                 (intercalate)
import qualified Data.Map                  as M
import           Data.Proxy
import           Data.Text                 (Text, isInfixOf, pack)
import           GHC.Generics
import           Network.HTTP.Client       (defaultManagerSettings, newManager,
                                            responseStatus)
import           Network.HTTP.Types        (Status (..))
import           Proxmox.Models
import           Proxmox.Models.Agent
import           Proxmox.Models.Cluster
import           Proxmox.Models.Network
import           Proxmox.Models.Node
import           Proxmox.Models.SDNNetwork
import           Proxmox.Models.Storage
import           Proxmox.Models.Task
import           Proxmox.Models.VM
import           Proxmox.Models.VMClone
import           Proxmox.Models.VMConfig
import           Proxmox.Schema
import           Servant.API
import           Servant.Client
import qualified Servant.Client.Streaming  as S
import           System.Timeout

api :: Proxy ProxmoxAPI
api = Proxy

getVersion
  :<|> getSDNZones
  :<|> getSDNNetworks
  :<|> createSDNNetwork
  :<|> applySDNSettings
  :<|> getVMConfig'
  :<|> getNodeVMs
  :<|> getNodeNetworks
  :<|> getNodes
  :<|> startVM
  :<|> stopVM
  :<|> getVMPower'
  :<|> deleteVM
  :<|> cloneVM
  :<|> deleteSDNNetwork
  :<|> putVMConfig
  :<|> getNodeStorage'
  :<|> getVMSnapshots
  :<|> deleteVMSnapshot
  :<|> rollbackVM
  :<|> createSnapshot
  :<|> getNodeTasks'
  :<|> getStorageContent
  :<|> allocateStorageContent
  :<|> asyncPutVMConfig
  :<|> applyNodeNetworks
  :<|> deleteNodeInterface
  :<|> createNodeInterface
  :<|> getClusterResources
  :<|> getAgentInfo
  :<|> postAgentExec
  :<|> getAgentExec
  :<|> postAgentFile = client api

waitAgentExec :: Text -> Int -> Int -> Int -> ClientM (Either String ProxmoxExecResponse)
waitAgentExec nodeName vmid commandId timeoutTime = let
  f :: ClientM ProxmoxExecResponse
  f = do
    (ProxmoxResponse { proxmoxData = d }) <- getAgentExec nodeName vmid (Just commandId)
    if not $ execExited d then do
      _ <- liftIO $ threadDelay 3_000_000
      f
    else pure d
  in do
  state <- ask
  r <- liftIO $ timeout timeoutTime (runClientM f state)
  case r of
    Nothing            -> pure (Left "Task reached timeout")
    (Just (Left e))    -> pure (Left . show $ e)
    (Just (Right res)) -> (pure . pure) res

getClusterVMs :: ClientM [ClusterResource]
getClusterVMs = getClusterResources (Just "vm") >>= \(ProxmoxResponse v _) -> pure v

getActiveNodeTasks :: Text -> Maybe Text -> Maybe Int -> ClientM [ProxmoxTask]
getActiveNodeTasks node tasktype limit = do
  (ProxmoxResponse tasks _) <- getNodeTasks' node Nothing limit Nothing Nothing (Just ActiveTasks) Nothing tasktype Nothing Nothing
  pure tasks

getNodeStorage :: Text -> ProxmoxStorageFilter -> ClientM [ProxmoxStorage]
getNodeStorage nodeName (ProxmoxStorageFilter { .. }) = do
  (ProxmoxResponse { proxmoxData = storages }) <- getNodeStorage' nodeName enabled storageTarget
  pure storages where
    enabled = case storageEnabled of
      (Just v) -> Just (NumericBoolWrapper v)
      Nothing  -> Nothing

getVMPower :: Text -> Int -> ClientM (ProxmoxResponse (Maybe ProxmoxVMStatusWrapper))
getVMPower nodeName vmid = do
  state <- ask
  res <- (liftIO . flip runClientM state) $ getVMPower' nodeName vmid
  case res of
    (Right (ProxmoxResponse { proxmoxData = resp }))                    -> pure (ProxmoxResponse { proxmoxData = Just resp, proxmoxMessage = Nothing })
    (Left exception@(FailureResponse _ (Response { responseStatusCode = status, responseBody = body }))) -> do
      case statusCode status of
        500          -> do
          let checkF v = "Configuration file" `isInfixOf` v && "does not exist" `isInfixOf` v
          if (checkF . pack . BS.unpack . statusMessage) status then
            pure (ProxmoxResponse { proxmoxData = Nothing, proxmoxMessage = Nothing })
          else do
            case decode body of
              (Just (ProxmoxResponse { proxmoxData = (), proxmoxMessage = (Just (String msg)) })) ->
                if checkF msg then
                  pure (ProxmoxResponse { proxmoxData = Nothing, proxmoxMessage = Nothing }) else throwError exception
              _anyOther -> throwError exception
        _otherStatus -> throwError exception
    (Left otherError)               -> throwError otherError

getVMConfig :: Text -> Int -> ClientM (ProxmoxResponse (Maybe ProxmoxVMConfig))
getVMConfig nodeName vmid = do
  state <- ask
  res <- (liftIO . flip runClientM state) $ getVMConfig' nodeName vmid
  case res of
    (Right resp)                    -> pure resp
    (Left exception@(FailureResponse _ (Response { responseStatusCode = status, responseBody = body }))) -> do
      case statusCode status of
        500          -> do
          let checkF v = "Configuration file" `isInfixOf` v && "does not exist" `isInfixOf` v
          if (checkF . pack . BS.unpack . statusMessage) status then
            pure (ProxmoxResponse { proxmoxData = Nothing, proxmoxMessage = Nothing })
          else do
            case decode body of
              (Just (ProxmoxResponse { proxmoxData = (), proxmoxMessage = (Just (String msg)) })) ->
                if checkF msg then
                  pure (ProxmoxResponse { proxmoxData = Nothing, proxmoxMessage = Nothing }) else throwError exception
              _anyOther -> throwError exception
        _otherStatus -> throwError exception
    (Left otherError)               -> throwError otherError

deleteVMConfig :: Text -> Int -> [String] -> ClientM (ProxmoxResponse ())
deleteVMConfig _ _ [] = pure (ProxmoxResponse () Nothing)
deleteVMConfig node vmid deleteList = putVMConfig node vmid (M.fromList [("delete", (String . pack . intercalate ",") deleteList)])

deleteVM' :: Text -> Int -> ProxmoxVMDeleteRequest -> ClientM (ProxmoxResponse String)
deleteVM' node vmid (ProxmoxVMDeleteRequest { .. }) = deleteVM
  node
  vmid
  (Just . NumericBoolWrapper $ proxmoxDestroyUnrefferenced)
  (Just . NumericBoolWrapper $ proxmoxPurgeVM)
  (Just . NumericBoolWrapper $ proxmoxSkipLock)

getNodesVMMap :: ClientM (M.Map Int ProxmoxVM)
getNodesVMMap = do
  (ProxmoxResponse { proxmoxData = nodes }) <- getNodes
  state <- ask
  res <- traverse (liftIO . flip runClientM state . getNodeVMsMap . pack . nodeName) nodes
  return $ foldr (M.unionWith const . fromRight M.empty) M.empty $ filter isRight res

getActiveNodesVMMap :: ClientM (M.Map Int ProxmoxVM)
getActiveNodesVMMap = do
  nodes <- getActiveNodes
  nodeMaps <- traverse (getNodeVMsMap . pack . nodeName) nodes
  return $ foldr (M.unionWith const) M.empty nodeMaps

getActiveNodeVMNodeMap :: ClientM (M.Map Int String)
getActiveNodeVMNodeMap = let
  f :: M.Map Int String -> [ProxmoxNode] -> ClientM (M.Map Int String)
  f acc [] = pure acc
  f acc (ProxmoxNode { nodeName = nodeName }:nodes) = do
    nodeMap <- getNodeVMsMap (pack nodeName)
    let newAcc = foldr (\(vmid, _) acc' -> M.insert vmid nodeName acc') acc (M.toList nodeMap)
    f newAcc nodes
  in do
    nodes <- getActiveNodes
    f M.empty nodes

getNodeVMsMap :: Text -> ClientM (M.Map Int ProxmoxVM)
getNodeVMsMap node = getNodeVMs node >>= f where
  f :: ProxmoxResponse [ProxmoxVM] -> ClientM (M.Map Int ProxmoxVM)
  f (ProxmoxResponse { proxmoxData = vms }) = (pure . M.fromList) $ map (\x -> (vmID x, x)) vms

-- shortcut for getting networks for plugging vms into
getBridgeNodeNetworks :: Text -> ClientM [ProxmoxNetwork]
getBridgeNodeNetworks node = do
  (ProxmoxNetworkResponse { proxmoxNetworks = nets }) <- getNodeNetworks node (Just AnyBridge)
  return nets

getActiveNodes :: ClientM [ProxmoxNode]
getActiveNodes = do
  (ProxmoxResponse { proxmoxData = nodes }) <- getNodes
  return $ filter ((== NodeOnline) . nodeStatus) nodes
