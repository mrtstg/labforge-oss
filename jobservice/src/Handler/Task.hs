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
{-# LANGUAGE NumericUnderscores  #-}
{-# LANGUAGE OverloadedStrings   #-}
{-# LANGUAGE RecordWildCards     #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TemplateHaskell     #-}
module Handler.Task
  ( processDelivery
  ) where

import           Api.Keycloak.Models
import           Api.Keycloak.Token
import           Api.Retry
import           Config
import           Control.Concurrent           (threadDelay)
import           Control.Concurrent.STM
import           Control.Exception            (SomeException, catch,
                                               displayException, fromException,
                                               throwIO, toException)
import           Control.Monad.IO.Class
import           Control.Monad.Logger
import           Control.Monad.Reader
import           Data.Aeson
import qualified Data.ByteString.Char8        as BS
import           Data.Maybe
import           Data.Text                    (Text, pack)
import qualified Data.Text                    as T
import           Data.Word                    (Word64)
import qualified Deployment.Client            as D
import           Deployment.Models.Deployment (DeploymentInstance (instanceState),
                                               DeploymentLogRequest (..),
                                               DeploymentStatus (..))
import           GHC.Clock                    (getMonotonicTimeNSec)
import           Handler.AllocateNode
import           Handler.Checks               (jobserviceRunChecks)
import           Handler.Deployment
import           Handler.ImageUsage
import           Handler.Power
import           Handler.Snapshot
import           Handler.Utils                (setDeploymentInstanceStatus)
import qualified Jobservice.Client            as J
import           Jobservice.Models
import           Lock
import           Network.AMQP
import           Network.HTTP.Types.Status    (status404)
import           Pool                         (withDeploymentSlot)
import           RabbitMQ
import           Servant.Client
import           Task
import           Utils.Time

-- API failures during admission or finalization require redelivery, not ack.
requireResponse :: Show e => Either String (Either e a) -> AppT a
requireResponse (Right (Right value)) = pure value
requireResponse (Left e) = liftIO $ throwIO $ WorkerFatal $ "Required task API call failed: " <> e
requireResponse (Right (Left e)) = liftIO $ throwIO $ WorkerFatal $ "Required task API call failed: " <> show e

setStatus :: Text -> Text -> AppT ()
setStatus key status = do
  api <- asks jobserviceApiEnv
  withTokenVariable (\token -> defaultRetryClientC api $ J.setTaskStatus key status (BearerWrapper token)) >>= requireResponse

isCancelled :: Text -> AppT Bool
isCancelled key = isTaskInStatus key "cancelled"

isTaskInStatus :: Text -> Text -> AppT Bool
isTaskInStatus key status = do
  api <- asks jobserviceApiEnv
  withTokenVariable (\token -> defaultRetryClientC api $ J.isTaskReachedStatus key status (BearerWrapper token)) >>= requireResponse

terminalOutcome :: Text -> AppT (Maybe TaskOutcome)
terminalOutcome key = do
  cancelled <- isCancelled key
  if cancelled then pure $ Just Cancelled else do
    failed <- isTaskInStatus key "failed"
    if failed then pure $ Just $ TaskFailed $ toException $ userError "Previous task attempt failed; explicit retry required"
    else do
      completed <- isTaskInStatus key "completed"
      pure $ if completed then Just Completed else Nothing

waitForCancel :: Text -> AppT ()
waitForCancel key = do
  cancelled <- isCancelled key
  unless cancelled $ liftIO (threadDelay 1_000_000) >> waitForCancel key

cleanupIO :: Config -> IO a -> IO a
cleanupIO cfg = maybe withinCleanupBudget withinTaskCleanup $ taskCleanupBudget cfg

withLock :: Text -> AppT a -> AppT a
withLock key action = do
  cfg <- ask
  liftIO $ withLeaseUsing (cleanupIO cfg) (redisConnection cfg) (BS.pack $ T.unpack key) 600 $ const $ appTIO action cfg

-- Report an interrupted operation while still owning its deployment lock.
-- A duplicate delivery waiting for another owner must not fail that owner's stand.
withDeploymentLock :: JobserviceMessageMeta -> AppT a -> AppT a
withDeploymentLock meta action = do
  cfg <- ask
  let key = BS.pack $ T.unpack $ jobserviceLockKey GenericLock $ deploymentId meta
      failOwned owns = cleanupIO cfg $ do
        owned <- owns
        started <- maybe (pure Nothing) readTVarIO $ taskStartedAt cfg
        when (owned && isJust started) $ do
          result <- appTIO (setDeploymentInstanceStatus meta Failed) cfg
          either (throwIO . WorkerFatal) pure result
  liftIO $ withLeaseUsing (cleanupIO cfg) (redisConnection cfg) key 600 $ \owns ->
    appTIO action cfg `catch` \(e :: SomeException) -> do
      case fromException e :: Maybe TaskDeferred of
        Just _  -> pure ()
        Nothing -> failOwned owns
      throwIO e

withCapacity :: TVar Int -> AppT a -> AppT a
withCapacity active action = do
  cfg <- ask
  liftIO $ withDeploymentSlot active (maxDeployments cfg) $ appTIO action cfg

-- Handlers never settle deliveries; admission and finalization own that lifecycle.
dispatch :: TVar Int -> AppT () -> Message -> Envelope -> JobserviceTask -> AppT ()
dispatch active begin msg env (JobserviceTask _ meta task) = case (meta, task) of
  (_, JobserviceUpdateUsedImages {}) -> begin >> cacheUsedImages
  (Just m@JobserviceMessageMeta { targetUserId = Just _ }, JobserviceAllocateNode {}) ->
    withDeploymentLock m $ withLock "allocate_node_lock" $ begin >> allocateNode (env, msg) m
  (Just m@JobserviceMessageMeta { deploymentId = dId, targetUserId = Just _ }, JobserviceDeployInstance {}) ->
    withDeploymentLock m $ withCapacity active $ do
      begin
      $(logInfo) $ "Deploying " <> dId
      deployInstance env m
  (Just m@JobserviceMessageMeta { deploymentId = dId, targetUserId = Just _ }, JobserviceDestroyInstance {}) ->
    withDeploymentLock m $ withCapacity active $ do
      begin
      $(logInfo) $ "Destroying " <> dId
      destroyInstance env m
  (Just m@JobserviceMessageMeta { deploymentId = dId }, JobservicePower powerOn mask) ->
    withLock (jobserviceLockKey PowerLock dId) $ begin >> jobservicePower m env powerOn mask
  (Just m@JobserviceMessageMeta { deploymentId = dId }, JobserviceSnapshot name delete mask comment) ->
    withLock (jobserviceLockKey SnapshotLock dId) $ begin >> jobserviceSnapshot m name delete mask comment
  (Just m@JobserviceMessageMeta { deploymentId = dId }, JobserviceRollback name mask) ->
    withLock (jobserviceLockKey SnapshotLock dId) $ begin >> jobserviceRollback m name mask
  (Just m@JobserviceMessageMeta { deploymentId = dId }, JobserviceRunChecks {}) ->
    withLock (jobserviceLockKey CheckLock dId) $ begin >> jobserviceRunChecks m
  _ -> liftIO $ throwIO $ userError $ "Invalid task format: " <> show task

reportFailure :: Maybe JobserviceMessageMeta -> Text -> AppT ()
reportFailure meta reason = forM_ meta $ \JobserviceMessageMeta { deploymentId = dId } -> do
  api <- asks deploymentEnv
  -- A destroyed/nonexistent instance has no log endpoint left to report to.
  reqLogTS <- getUnixIntTimeMs
  result <- withTokenVariable $ \token -> defaultRetryClientC api $ D.postInstanceLog dId (DeploymentLogRequest reason reqLogTS) (BearerWrapper token)
  case result of
    Right (Left (FailureResponse _ response)) | responseStatusCode response == status404 -> pure ()
    _ -> void $ requireResponse result

processDelivery :: Config -> TVar Int -> Int -> (Word64, Message, Envelope) -> IO ()
processDelivery cfg active worker (admitted, incoming, env) = do
  cleanup <- newCleanupBudget
  started <- newTVarIO Nothing
  let message = annotateDelivery (envRedelivered env) incoming
      scoped = cfg {taskCleanupBudget=Just cleanup, taskStartedAt=Just started}
      action = processDeliveryWithBudget scoped active worker (admitted, message, env)
      deferred reason = appTIO (do
        $(logInfo) $ "Deferring delivery " <> pack (show $ envDeliveryTag env) <> ": " <> reason
        liftIO $ cleanupIO scoped $ deferDelivery (rabbitConnection cfg) (retryExchange cfg) (retryDelayMs cfg) message env) scoped
  case eitherDecode (msgBody message) of
    Right (JobserviceTask (Just key) _ _) ->
      withLeaseUsing (cleanupIO scoped) (redisConnection cfg) (BS.pack $ "jobservice-task:" <> T.unpack key) 15 (const action)
        `catch` \(TaskDeferred reason) -> deferred reason
    _ -> action

processDeliveryWithBudget :: Config -> TVar Int -> Int -> (Word64, Message, Envelope) -> IO ()
processDeliveryWithBudget cfg active worker (admitted, msg, env) = appTIO process cfg
  where
  process = case eitherDecode (msgBody msg) of
    Left e -> do
      $(logError) $ "Malformed delivery " <> pack (show $ envDeliveryTag env) <> ": " <> pack e
      liftIO $ ackEnv env
    Right task@(JobserviceTask key meta message) -> do
      let begin = do
            forM_ key $ \k -> setStatus k "running"
            now <- liftIO getMonotonicTimeNSec
            forM_ (taskStartedAt cfg) $ \started -> liftIO $ atomically $ writeTVar started $ Just now
          label = "Task " <> fromMaybe "-" key <> " deployment=" <> maybe "-" deploymentId meta
               <> " delivery=" <> pack (show $ envDeliveryTag env) <> " worker=" <> pack (show worker)
          execute = do
            terminal <- maybe (pure Nothing) terminalOutcome key
            case terminal of
              Just outcome -> pure outcome
              Nothing -> do
                wasRunning <- if previouslyRedelivered msg then maybe (pure False) (`isTaskInStatus` "running") key else pure False
                let monitor = fmap (\k -> appTIO (waitForCancel k) cfg) key
                    action = case (wasRunning, key, meta) of
                      (True, Just k, Just m) | message `elem` [JobserviceAllocateNode, JobserviceDeployInstance] ->
                        withDeploymentLock m $ do
                          begin
                          stillRunning <- isTaskInStatus k "running"
                          when stillRunning $ do
                            api <- asks deploymentEnv
                            instanceResult <- withTokenVariable $ \token -> defaultRetryClientC api $ D.getDeploymentInstance (deploymentId m) (BearerWrapper token)
                            case instanceResult of
                              Right (Left (FailureResponse _ response)) | responseStatusCode response == status404 ->
                                liftIO $ throwIO $ userError "Deployment instance was already removed"
                              _ -> pure ()
                            instanceData <- requireResponse instanceResult
                            let deployed = message == JobserviceDeployInstance && instanceState instanceData == Deployed
                                allocationAlreadyPassed = message == JobserviceAllocateNode && instanceState instanceData /= Created
                            unless (deployed || allocationAlreadyPassed) $
                              liftIO $ throwIO $ userError "Previous task attempt was interrupted; inspect Proxmox resources before explicitly retrying"
                      _ -> dispatch active begin msg env task
                liftIO $ raceCancellation monitor $ appTIO action cfg
      $(logInfo) $ label <> " received"
      started <- maybe (liftIO $ newTVarIO Nothing) pure $ taskStartedAt cfg
      outcome <- liftIO $ runTaskOnStart (taskExecutionTimeout cfg * 1_000_000) started $ appTIO execute cfg
      liftIO $ cleanupIO cfg $ appTIO (do
        case outcome of
          Completed -> forM_ key $ \k -> setStatus k "completed"
          Cancelled -> do
            reportFailure meta "Задача отменена; выполнение остановлено."
            forM_ key $ \k -> setStatus k "cancelled"
          TimedOut -> do
            reportFailure meta $ "Превышено время выполнения задачи: " <> pack (show $ taskExecutionTimeout cfg) <> " с."
            forM_ key $ \k -> setStatus k "failed"
          Deferred reason -> do
            $(logInfo) $ "Deferring " <> label <> ": " <> reason
            liftIO $ deferDelivery (rabbitConnection cfg) (retryExchange cfg) (retryDelayMs cfg) msg env
          TaskFailed e -> do
            reportFailure meta $ "Ошибка задачи: " <> pack (displayException e)
            forM_ key $ \k -> setStatus k "failed"
        end <- liftIO getMonotonicTimeNSec
        let seconds = (end - admitted) `div` 1_000_000_000
        let text = label <> " outcome=" <> pack (show outcome) <> " elapsed=" <> pack (show seconds) <> "s"
        case outcome of
          Completed  -> $(logInfo) text
          Cancelled  -> $(logWarn) text
          Deferred _ -> $(logDebug) text
          _          -> $(logError) text
        case outcome of
          Deferred _ -> pure ()
          _          -> liftIO $ ackEnv env) cfg
