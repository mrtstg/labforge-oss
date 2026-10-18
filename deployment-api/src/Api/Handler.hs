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
{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings  #-}
{-# LANGUAGE RecordWildCards    #-}
{-# LANGUAGE TemplateHaskell    #-}
module Api.Handler (handleTask, checkStands) where

import           Api.Keycloak.Models
import           Api.Keycloak.Models.User
import           Api.Keycloak.Token
import           Api.Keycloak.Utils
import           Api.Retry
import           Auth.Client
import           Config
import           Control.Concurrent
import           Control.Concurrent.STM
import           Control.Exception
import           Control.Monad.Logger
import           Control.Monad.Reader
import qualified Data.Map                     as M
import           Data.Maybe
import           Data.Text                    (Text, pack, unpack)
import qualified Data.Text                    as T
import           Database
import           Database.Persist
import           Database.Persist.Postgresql
import           Deployment.Models.Deployment
import qualified Jobservice.Client            as J
import           Jobservice.Models
import           Models
import           Proxmox.Models.Agent
import           Service.Environment
import           System.Random
import           Utils.Time

generateGroupKey :: (MonadIO m) => Int -> Maybe Text -> Maybe Int -> m Text
generateGroupKey tID authorID ts' = do
  ts <- maybe getUnixIntTime pure ts'
  uid <- randomRIO (1_000_000 :: Int, 9_999_999)
  pure $ T.pack (show tID <> "-" <> show ts <> "-" <> show uid <> "-") <> fromMaybe "none" authorID

checkStands :: AppT ()
checkStands = do
  $(logInfo) "Checking stands"
  templatesWithChecks <- runDB $ selectList [ DeploymentTemplateDataChecks !=. [] ] []
  forM_ templatesWithChecks $ \(Entity t (DeploymentTemplateData { deploymentTemplateDataCheckPolicy = DeploymentCheckPolicy { .. }})) -> do
    reqTs <- getUnixIntTime
    if deploymentCheckActivityWindow == 0 then pure () else do
      uncheckedInstances <- runDB $ selectList [ DeploymentInstanceDataLastCheckUpdateTime <=. reqTs - deploymentCheckDelay, DeploymentInstanceDataLastAccessedTime >=. reqTs - deploymentCheckActivityWindow, DeploymentInstanceDataParent ==. t ] []
      unless (null uncheckedInstances) $ do
        $(logInfo) $ T.pack $ "Found " <> show (length uncheckedInstances) <> " unchecked instances."
      jobserviceEnv <- asks $ getEnvFor JobserviceAPI
      mapM_ (\(Entity (DeploymentInstanceDataKey t) (DeploymentInstanceData { .. })) -> withTokenVariable $ \token -> defaultRetryClientC jobserviceEnv $ J.insertJobserviceMessage (JobserviceTask (Just $ "autocheck-" <> t) (Just JobserviceMessageMeta {targetUserId=Just deploymentInstanceDataOwnerId, actionGroup=Nothing, authorId=Nothing, deploymentId=t, templateId=(fromIntegral . fromSqlKey) deploymentInstanceDataParent}) JobserviceRunChecks) (BearerWrapper token)) uncheckedInstances
    liftIO $ threadDelay 5_000_000

handleTask :: TQueue QueryRequest -> QueryRequest -> AppT ()
handleTask _ (GroupDeployment tID groupName authorID) = do
  $(logDebug) $ "Creating group deployment for " <> groupName <> "(" <> (pack . show) tID <> ")"
  authEnv <- asks $ getEnvFor AuthService
  groupMembersResp <- withTokenVariable' $ \t -> runClientApp authEnv $ getAllGroupMembers groupName (BearerWrapper t)
  case groupMembersResp of
    (Left e) -> $(logError) $ "Group members request error: " <> (pack . show) e
    (Right users) -> do
      ts <- getUnixIntTime
      groupKey <- generateGroupKey tID authorID (Just ts)
      let usersId = map userID users
      existingDeployments <- runDB $ selectList [
        DeploymentInstanceDataOwnerId <-. usersId,
        DeploymentInstanceDataParent ==. DeploymentTemplateDataKey (fromIntegral tID),
        DeploymentInstanceDataState ==. Created,
        DeploymentInstanceDataDeployConfig !=. Nothing
        ] []
      jobserviceEnv <- asks $ getEnvFor JobserviceAPI
      mapM_ (\(Entity (DeploymentInstanceDataKey t) (DeploymentInstanceData { .. })) -> withTokenVariable $ \token -> defaultRetryClient jobserviceEnv $ J.insertJobserviceMessage' (JobserviceDeployInstance {}) (Just JobserviceMessageMeta {targetUserId=Just deploymentInstanceDataOwnerId, actionGroup=Just groupKey, authorId=authorID, deploymentId=t, templateId=(fromIntegral . fromSqlKey) deploymentInstanceDataParent}) (BearerWrapper token)) existingDeployments
      templateData <- runDB $ selectFirst [ DeploymentTemplateDataId ==. DeploymentTemplateDataKey (fromIntegral tID) ] []
      case templateData of
        Nothing -> pure ()
        (Just (Entity _ deploymentTemplate)) -> do
          newDeploymentsKeys <- createMissingDeployments deploymentTemplate (DeploymentTemplateDataKey $ fromIntegral tID) tID (Just groupKey) authorID users
          newDeployments <- runDB $ selectList [ DeploymentInstanceDataId <-. map DeploymentInstanceDataKey newDeploymentsKeys ] []
          mapM_ (\(Entity (DeploymentInstanceDataKey t) (DeploymentInstanceData { .. })) -> withTokenVariable $ \token -> defaultRetryClient jobserviceEnv $ J.insertJobserviceMessage' ((JobserviceAllocateNode {})) (Just JobserviceMessageMeta {targetUserId=Just deploymentInstanceDataOwnerId, actionGroup=Just groupKey, authorId=authorID, deploymentId=t, templateId=(fromIntegral . fromSqlKey) deploymentInstanceDataParent}) (BearerWrapper token)) newDeployments
handleTask _ (GroupDestroy tID groupName authorID forceDestroy) = do
  $(logDebug) $ "Creating group destroy for " <> groupName <> "(" <> (pack . show) tID <> ")"
  authEnv <- asks $ getEnvFor AuthService
  groupMembersResp <- withTokenVariable' $ \t -> runClientApp authEnv $ getAllGroupMembers groupName (BearerWrapper t)
  case groupMembersResp of
    (Left e) -> $(logError) $ "Group members request error: " <> (pack . show) e
    (Right users) -> do
      ts <- getUnixIntTime
      groupKey <- generateGroupKey tID authorID (Just ts)
      let usersId = map userID users
      existingDeployments <- runDB $ selectList (if forceDestroy then [
        DeploymentInstanceDataOwnerId <-. usersId,
        DeploymentInstanceDataParent ==. DeploymentTemplateDataKey (fromIntegral tID)
        ] else [
        DeploymentInstanceDataOwnerId <-. usersId,
        DeploymentInstanceDataParent ==. DeploymentTemplateDataKey (fromIntegral tID),
        DeploymentInstanceDataState !=. Destroying,
        DeploymentInstanceDataState !=. Deploying,
        DeploymentInstanceDataDeployConfig !=. Nothing
        ]) []
      jobserviceEnv <- asks $ getEnvFor JobserviceAPI
      mapM_ (\(Entity (DeploymentInstanceDataKey t) (DeploymentInstanceData { .. })) -> withTokenVariable $ \token -> defaultRetryClient jobserviceEnv $ J.insertJobserviceMessage' (JobserviceDestroyInstance {}) (Just JobserviceMessageMeta {targetUserId=Just deploymentInstanceDataOwnerId, actionGroup=Just groupKey, authorId=authorID, deploymentId=t, templateId=(fromIntegral . fromSqlKey) deploymentInstanceDataParent}) (BearerWrapper token)) existingDeployments
handleTask _ (GroupRollback tID groupName snapName mask) = do
  $(logDebug) $ "Creating group rollback for " <> groupName <> "(" <> (pack . show) tID <> ")"
  authEnv <- asks $ getEnvFor AuthService
  groupMembersResp <- withTokenVariable' $ \t -> runClientApp authEnv $ getAllGroupMembers groupName (BearerWrapper t)
  case groupMembersResp of
    (Left e) -> $(logError) $ "Group members request error: " <> (pack . show) e
    (Right users) -> do
      let usersId = map userID users
      existingDeployments <- runDB $ selectList [
        DeploymentInstanceDataOwnerId <-. usersId,
        DeploymentInstanceDataParent ==. DeploymentTemplateDataKey (fromIntegral tID),
        DeploymentInstanceDataState ==. Deployed,
        DeploymentInstanceDataDeployConfig !=. Nothing
        ] []
      jobserviceEnv <- asks $ getEnvFor JobserviceAPI
      mapM_ (\(Entity (DeploymentInstanceDataKey t) (DeploymentInstanceData { .. })) -> withTokenVariable $ \token -> defaultRetryClient jobserviceEnv $ J.insertJobserviceMessage' (JobserviceRollback snapName mask) (Just JobserviceMessageMeta {targetUserId=Just deploymentInstanceDataOwnerId, actionGroup=Nothing, authorId=Nothing, deploymentId=t, templateId=(fromIntegral . fromSqlKey) deploymentInstanceDataParent}) (BearerWrapper token)) existingDeployments
handleTask _ (GroupMakeSnapshot tID groupName snapName mask) = do
  authEnv <- asks $ getEnvFor AuthService
  groupMembersResp <- withTokenVariable' $ \t -> runClientApp authEnv $ getAllGroupMembers groupName (BearerWrapper t)
  case groupMembersResp of
    (Left e) -> $(logError) $ "Group members request error: " <> (pack . show) e
    (Right users) -> do
      let usersId = map userID users
      existingDeployments <- runDB $ selectList [
        DeploymentInstanceDataOwnerId <-. usersId,
        DeploymentInstanceDataParent ==. DeploymentTemplateDataKey (fromIntegral tID),
        DeploymentInstanceDataState ==. Deployed,
        DeploymentInstanceDataDeployConfig !=. Nothing
        ] []
      jobserviceEnv <- asks $ getEnvFor JobserviceAPI
      mapM_ (\(Entity (DeploymentInstanceDataKey t) (DeploymentInstanceData { .. })) -> withTokenVariable $ \token -> defaultRetryClient jobserviceEnv $ J.insertJobserviceMessage' (JobserviceSnapshot snapName False mask "") (Just JobserviceMessageMeta {targetUserId=Just deploymentInstanceDataOwnerId, actionGroup=Nothing, authorId=Nothing, deploymentId=t, templateId=(fromIntegral . fromSqlKey) deploymentInstanceDataParent}) (BearerWrapper token)) existingDeployments
handleTask _ (GroupDeleteSnapshot tID groupName snapName mask) = do
  authEnv <- asks $ getEnvFor AuthService
  groupMembersResp <- withTokenVariable' $ \t -> runClientApp authEnv $ getAllGroupMembers groupName (BearerWrapper t)
  case groupMembersResp of
    (Left e) -> $(logError) $ "Group members request error: " <> (pack . show) e
    (Right users) -> do
      let usersId = map userID users
      existingDeployments <- runDB $ selectList [
        DeploymentInstanceDataOwnerId <-. usersId,
        DeploymentInstanceDataParent ==. DeploymentTemplateDataKey (fromIntegral tID),
        DeploymentInstanceDataState ==. Deployed,
        DeploymentInstanceDataDeployConfig !=. Nothing
        ] []
      jobserviceEnv <- asks $ getEnvFor JobserviceAPI
      mapM_ (\(Entity (DeploymentInstanceDataKey t) (DeploymentInstanceData { .. })) -> withTokenVariable $ \token -> defaultRetryClient jobserviceEnv $ J.insertJobserviceMessage' (JobserviceSnapshot snapName True mask "") (Just JobserviceMessageMeta {targetUserId=Just deploymentInstanceDataOwnerId, actionGroup=Nothing, authorId=Nothing, deploymentId=t, templateId=(fromIntegral . fromSqlKey) deploymentInstanceDataParent}) (BearerWrapper token)) existingDeployments
handleTask _ (GroupPower tID groupName powerOn mask) = do
  authEnv <- asks $ getEnvFor AuthService
  groupMembersResp <- withTokenVariable' $ \t -> runClientApp authEnv $ getAllGroupMembers groupName (BearerWrapper t)
  case groupMembersResp of
    (Left e) -> $(logError) $ "Group members request error: " <> (pack . show) e
    (Right users) -> do
      let usersId = map userID users
      existingDeployments <- runDB $ selectList [
        DeploymentInstanceDataOwnerId <-. usersId,
        DeploymentInstanceDataParent ==. DeploymentTemplateDataKey (fromIntegral tID),
        DeploymentInstanceDataState !=. Created,
        DeploymentInstanceDataState !=. Destroying,
        DeploymentInstanceDataState !=. Deploying,
        DeploymentInstanceDataDeployConfig !=. Nothing
        ] []
      jobserviceEnv <- asks $ getEnvFor JobserviceAPI
      mapM_ (\(Entity (DeploymentInstanceDataKey t) (DeploymentInstanceData { .. })) -> withTokenVariable $ \token -> defaultRetryClient jobserviceEnv $ J.insertJobserviceMessage' (JobservicePower powerOn mask) (Just JobserviceMessageMeta {targetUserId=Just deploymentInstanceDataOwnerId, actionGroup=Nothing, authorId=Nothing, deploymentId=t, templateId=(fromIntegral . fromSqlKey) deploymentInstanceDataParent}) (BearerWrapper token)) existingDeployments
handleTask _ (GroupCheck tID groupName authorID) = do
  t <- runDB $ get (toSqlKey . fromIntegral $ tID)
  case t of
    Nothing -> pure ()
    Just (DeploymentTemplateData { .. }) -> do
      if null deploymentTemplateDataChecks then pure () else do
        authEnv <- asks $ getEnvFor AuthService
        groupMembersResp <- withTokenVariable' $ \t -> runClientApp authEnv $ getAllGroupMembers groupName (BearerWrapper t)
        case groupMembersResp of
          (Left e) -> $(logError) $ "Group members request error: " <> (pack . show) e
          (Right users) -> do
            let usersId = map userID users
            existingDeployments <- runDB $ selectList [
              DeploymentInstanceDataOwnerId <-. usersId,
              DeploymentInstanceDataParent ==. DeploymentTemplateDataKey (fromIntegral tID),
              DeploymentInstanceDataState !=. Created,
              DeploymentInstanceDataState !=. Destroying,
              DeploymentInstanceDataState !=. Deploying,
              DeploymentInstanceDataDeployConfig !=. Nothing
              ] []
            jobserviceEnv <- asks $ getEnvFor JobserviceAPI
            mapM_ (\(Entity (DeploymentInstanceDataKey t) (DeploymentInstanceData { .. })) -> withTokenVariable $ \token -> defaultRetryClient jobserviceEnv $ J.insertJobserviceMessage' JobserviceRunChecks (Just JobserviceMessageMeta {targetUserId=Just deploymentInstanceDataOwnerId, actionGroup=Nothing, authorId=authorID, deploymentId=t, templateId=(fromIntegral . fromSqlKey) deploymentInstanceDataParent}) (BearerWrapper token)) existingDeployments
        pure ()
handleTask _ r = do
  $(logInfo) $ (pack . show) r
  pure ()

createMissingDeployments :: DeploymentTemplateData -> Key DeploymentTemplateData -> Int -> Maybe Text -> Maybe Text -> [BriefUser] -> AppT [Text]
createMissingDeployments (DeploymentTemplateData { .. }) tID tIDnum groupKey authorID = helper [] where
  helper :: [Text] -> [BriefUser] -> AppT [Text]
  helper acc [] = pure acc
  helper acc (BriefUser { .. }:users) = do
    let key = userID <> "-" <> (pack . show) tIDnum
    instanceExists <- runDB $ exists [ DeploymentInstanceDataId ==. DeploymentInstanceDataKey key ]
    if instanceExists then helper acc users else do
      let instanceEntity = DeploymentInstanceData { deploymentInstanceDataVmLinks=M.empty
        , deploymentInstanceDataState=Created
        , deploymentInstanceDataParent=tID
        , deploymentInstanceDataOwnerId=userID
        , deploymentInstanceDataNetworkNamesMap=M.empty
        , deploymentInstanceDataDeployConfig=Nothing
        , deploymentInstanceDataResults=map (\(DeploymentCriterion { .. }) -> DeploymentCriterionResult {deploymentCriterionResultName=deploymentCriterionName, deploymentCriterionResult=ProxmoxExecResponse {execStdoutCropped=False, execStdout=Nothing, execStderrCropped=False, execStderr=Nothing, execSignal=Nothing, execExitcode=Just (-1), execExited=True}}) deploymentTemplateDataChecks
        , deploymentInstanceDataLastAccessedTime=0
        , deploymentInstanceDataLastCheckUpdateTime=0
        }
      _ <- runDB $ insertKey (DeploymentInstanceDataKey key) instanceEntity
      helper (key:acc) users
