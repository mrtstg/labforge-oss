{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
module Main (main) where

import RabbitMQ
import Task
import Lock
import Pool
import Handler.Task (processDelivery)
import Config (positiveSetting)
import Api.Keycloak.Token (TokenVariableFunctions(..), createTokenVar)
import qualified Config as C
import Data.Aeson (Value(Null), eitherDecode, encode, object, toJSON, (.=))
import Proxmox.Deploy.Models.Config (emptyDeployConfig)
import GHC.Clock (getMonotonicTimeNSec)
import Jobservice.Models
import Network.HTTP.Client (newManager, defaultManagerSettings, managerSetProxy, noProxy)
import Network.AMQP.Types (FieldTable(..), FieldValue(..))
import Network.HTTP.Types.Status (status200, status404, status500)
import Network.Wai
import Network.Wai.Handler.Warp (testWithApplication)
import Servant.Client (mkClientEnv, parseBaseUrl)
import Control.Concurrent (threadDelay)
import qualified Control.Concurrent.Async as A
import Control.Concurrent.STM
import Control.Exception
import Control.Monad (forM_, unless, void)
import qualified Data.ByteString.Char8 as BS
import qualified Data.Text as T
import qualified Database.Redis as R
import Network.AMQP
import System.Environment (lookupEnv)
import System.Random (randomIO)
import System.Timeout (timeout)
import Data.Word (Word64)

checkTest :: String -> Bool -> IO ()
checkTest name ok = unless ok $ throwIO $ userError name

isTimedOut :: TaskOutcome -> Bool
isTimedOut TimedOut = True
isTimedOut _ = False

isDeferred :: TaskOutcome -> Bool
isDeferred (Deferred _) = True
isDeferred _ = False

isCompleted :: TaskOutcome -> Bool
isCompleted Completed = True
isCompleted _ = False

isCancelled :: TaskOutcome -> Bool
isCancelled Cancelled = True
isCancelled _ = False

isFailed :: TaskOutcome -> Bool
isFailed (TaskFailed _) = True
isFailed _ = False

coreTests :: IO ()
coreTests = do
  checkTest "default timeout" $ positiveSetting "timeout" 3600 maxBound Nothing == Right 3600
  checkTest "custom timeout" $ positiveSetting "timeout" 3600 maxBound (Just "14400") == Right 14400
  forM_ ["0", "-1", "abc", "18446744073709551617", "99999999999999999999999999999999999999"] $ \raw ->
    checkTest ("invalid timeout " <> raw) $ case positiveSetting "timeout" 3600 100000 (Just raw) of
      Left _ -> True
      Right _ -> False
  runTaskFor 100_000 Nothing (pure ()) >>= checkTest "normal completion" . isCompleted
  runTaskFor 100_000 Nothing (throwIO $ userError "real handler failure") >>= checkTest "handler failure" . isFailed
  ran <- newTVarIO False
  runTaskFor 0 Nothing (atomically $ writeTVar ran True) >>= checkTest "expired admission" . isTimedOut
  readTVarIO ran >>= checkTest "expired delivery not executed" . not
  forM_ [Nothing, Just (threadDelay 20_000)] $ \monitor -> do
    active <- newTVarIO 0
    released <- newEmptyTMVarIO
    outcome <- runTaskFor 80_000 monitor $ withDeploymentSlot active 1 $
      threadDelay 10_000_000 `finally` atomically (putTMVar released ())
    checkTest "deadline/cancellation outcome" $ maybe (isTimedOut outcome) (const $ isCancelled outcome) monitor
    readTVarIO active >>= checkTest "capacity released before outcome" . (==0)
    atomically (tryReadTMVar released) >>= checkTest "finalizer ran" . (==Just ())
    runTaskFor 80_000 Nothing (withDeploymentSlot active 1 $ pure ()) >>= checkTest "next task admitted" . isCompleted
  active <- newTVarIO 1
  runTaskFor 20_000 Nothing (withDeploymentSlot active 1 $ pure ()) >>= checkTest "capacity contention defers immediately" . isDeferred
  readTVarIO active >>= checkTest "cancelled waiter did not release someone else's slot" . (==1)
  atomically $ writeTVar active 0
  maximumActive <- newTVarIO 0
  outcomes <- A.mapConcurrently (\_ -> runTaskFor 100_000 Nothing $ withDeploymentSlot active 2 $ do
    atomically $ readTVar active >>= \n -> modifyTVar' maximumActive (max n)
    threadDelay 20_000) [1..16 :: Int]
  checkTest "busy callers defer rather than occupying threads" $ any isDeferred outcomes
  readTVarIO maximumActive >>= checkTest "atomic deployment limit" . (<=2)
  readTVarIO active >>= checkTest "all capacity returned" . (==0)
  fatal <- try $ runTaskFor 80_000 Nothing $ throwIO $ WorkerFatal "lost broker"
  checkTest "fatal failures reach supervisor" $ case fatal of
    Left (_ :: WorkerFatal) -> True
    Right _ -> False
  cancelled <- try $ runTaskFor 80_000 Nothing $ throwIO A.AsyncCancelled
  checkTest "asynchronous cancellation not swallowed" $ case cancelled of
    Left (_ :: A.AsyncCancelled) -> True
    Right _ -> False
  forM_ [False, True] $ \workerFailure -> do
    stopped <- newEmptyTMVarIO
    started <- newEmptyTMVarIO
    let worker = (atomically (putTMVar started ()) >> threadDelay 10_000_000)
                 `finally` atomically (putTMVar stopped ())
        signalFailure = atomically (readTMVar started) >> throwIO (WorkerFatal "injected infrastructure failure")
    failure <- try $ supervise (if workerFailure then threadDelay 10_000_000 else signalFailure)
      (worker : [signalFailure | workerFailure])
    checkTest "supervisor propagated failure" $ case failure of
      Left (_ :: WorkerFatal) -> True
      Right _ -> False
    atomically (tryReadTMVar stopped) >>= checkTest "supervisor cancelled worker" . (==Just ())
  cleanup <- newCleanupBudget
  now <- getMonotonicTimeNSec
  atomically $ writeTVar cleanup $ Just now
  finalized <- newTVarIO False
  expired <- try $ withinTaskCleanup cleanup $ atomically $ writeTVar finalized True
  checkTest "exhausted cleanup budget reaches supervisor" $ case expired of
    Left (_ :: WorkerFatal) -> True
    Right _ -> False
  readTVarIO finalized >>= checkTest "cleanup cannot reset an exhausted shared budget" . not
  start <- newTVarIO Nothing
  measured <- getMonotonicTimeNSec
  outcome <- runTaskOnStart 80_000 start $ do
    threadDelay 40_000
    now <- getMonotonicTimeNSec
    atomically $ writeTVar start $ Just now
    threadDelay 60_000
    pure Completed
  checkTest "admission time does not consume execution allowance" $ isCompleted outcome
  end <- getMonotonicTimeNSec
  checkTest "test exceeded one allowance including admission" $ end - measured >= 80_000_000
  began <- getMonotonicTimeNSec
  start2 <- newTVarIO $ Just began
  runTaskOnStart 20_000 start2 (threadDelay 100_000 >> pure Completed) >>= checkTest "started task still has execution deadline" . isTimedOut
  checkTest "redelivery marker preserved when message is republished" $ previouslyRedelivered $ annotateDelivery False $ annotateDelivery True newMsg
  putStrLn "PASS: deadlines, cancellation, failures, capacity, configuration and supervision"

redisTests :: String -> IO ()
redisTests port = bracket (R.connect R.defaultConnectInfo {R.connectPort = R.PortNumber $ read port}) R.disconnect $ \connection -> do
  suffix <- randomIO :: IO Word64
  let key = BS.pack $ "jobservice-test:" <> show suffix
      getKey = R.runRedis connection $ R.get key
  withLease connection key 1 $ do
    threadDelay 1_500_000
    ttl <- R.runRedis connection $ R.ttl key
    checkTest "lock renewed beyond initial expiry" $ either (const False) (>=0) ttl
  getKey >>= checkTest "normal lock release" . (==Right Nothing)
  runTaskFor 50_000 Nothing (withLease connection key 2 $ threadDelay 10_000_000) >>= checkTest "lock execution deadline" . isTimedOut
  getKey >>= checkTest "lock released after timeout" . (==Right Nothing)
  runTaskFor 100_000 Nothing (withLease connection key 2 $ throwIO $ userError "injected handler failure") >>= checkTest "lock handler failure" . isFailed
  getKey >>= checkTest "lock released after exception" . (==Right Nothing)
  void $ R.runRedis connection $ R.setex key 10 "other-owner"
  runTaskFor 50_000 Nothing (withLease connection key 2 $ pure ()) >>= checkTest "lock contention defers immediately" . isDeferred
  getKey >>= checkTest "contender cannot release owner lock" . (==Right (Just "other-owner"))
  void $ R.runRedis connection $ R.del [key]
  entered <- newEmptyTMVarIO
  A.withAsync (runTaskFor 2_000_000 Nothing $ withLease connection key 1 $
    atomically (putTMVar entered ()) >> threadDelay 10_000_000) $ \task -> do
      atomically $ takeTMVar entered
      void $ R.runRedis connection $ R.setex key 10 "replacement-owner"
      A.wait task >>= checkTest "ownership loss cancels execution" . isFailed
  getKey >>= checkTest "stale release preserves replacement owner" . (==Right (Just "replacement-owner"))
  void $ R.runRedis connection $ R.del [key]
  putStrLn "PASS: Redis renewal, contention, cancellation, exception cleanup and ownership loss"

amqpTests :: String -> IO ()
amqpTests port = bracket (openConnection' "127.0.0.1" (read port) "/" "guest" "guest") closeConnection $ \connection -> do
  suffix <- randomIO :: IO Word64
  channel <- openChannel connection
  failure <- newEmptyTMVarIO
  addChannelExceptionHandler channel $ \e -> atomically $ void $ tryPutTMVar failure (displayException e)
  let queue = T.pack $ "jobservice-test-" <> show suffix
  void $ declareQueue channel newQueue {queueName=queue, queueAutoDelete=True}
  qos channel 0 1 False
  deliveries <- newTQueueIO
  void $ consumeMsgs channel queue Ack $ \(_,env) -> atomically $ writeTQueue deliveries env
  void $ publishMsg channel "" queue newMsg {msgBody="first"}
  void $ publishMsg channel "" queue newMsg {msgBody="second"}
  first <- timeout 5_000_000 $ atomically $ readTQueue deliveries
  checkTest "first delivery received" $ case first of Just _ -> True; Nothing -> False
  early <- timeout 100_000 $ atomically $ readTQueue deliveries
  checkTest "prefetch bounds outstanding deliveries" $ case early of Nothing -> True; Just _ -> False
  forM_ first ackEnv
  second <- timeout 5_000_000 $ atomically $ readTQueue deliveries
  checkTest "ack permits next delivery" $ case second of Just _ -> True; Nothing -> False
  forM_ second ackEnv
  stopped <- newEmptyTMVarIO
  -- A genuine broker PRECONDITION_FAILED must wake the supervisor.
  A.withAsync (try $ supervise (atomically (readTMVar failure) >>= throwIO . WorkerFatal)
    [threadDelay 10_000_000 `finally` atomically (putTMVar stopped ())]) $ \supervisor -> do
      void (try (declareQueue channel newQueue {queueName=queue, queueDurable=True}) :: IO (Either AMQPException (T.Text, Int, Int)))
      result <- timeout 5_000_000 $ A.wait supervisor
      checkTest "channel error terminates supervised runtime" $ case result of
        Just (Left (_ :: WorkerFatal)) -> True
        _ -> False
  atomically (tryReadTMVar stopped) >>= checkTest "channel failure cancels workers" . (==Just ())
  -- With a short broker timeout, test the actual failure seen in the remote logs.
  channel2 <- openChannel connection
  timedOut <- newEmptyTMVarIO
  addChannelExceptionHandler channel2 $ \e -> atomically $ void $ tryPutTMVar timedOut (displayException e)
  let queue2 = queue <> "-timeout"
  void $ declareQueue channel2 newQueue {queueName=queue2, queueAutoDelete=True}
  qos channel2 0 1 False
  void $ consumeMsgs channel2 queue2 Ack $ \_ -> pure ()
  void $ publishMsg channel2 "" queue2 newMsg {msgBody="unacknowledged"}
  reason <- timeout 90_000_000 $ atomically $ takeTMVar timedOut
  checkTest "broker acknowledgement timeout detected" $ maybe False (T.isInfixOf "timed out" . T.pack) reason
  closed <- newEmptyTMVarIO
  addConnectionClosedHandler connection True $ atomically $ void $ tryPutTMVar closed ()
  closeConnection connection
  timeout 5_000_000 (atomically $ takeTMVar closed) >>= checkTest "connection closure detected" . (==Just ())
  putStrLn "PASS: RabbitMQ prefetch, channel failure, acknowledgement timeout and connection closure"


-- Exercise the real delivery finalizer with a broker, Redis and HTTP service doubles.
deliveryTests :: String -> String -> IO ()
deliveryTests redisPort amqpPort = do
  statuses <- newTVarIO ([] :: [(T.Text, T.Text)])
  patches <- newTVarIO (0 :: Int)
  cancelNext <- newTVarIO False
  slowReads <- newTVarIO False
  failReports <- newTVarIO False
  standState <- newTVarIO ("created" :: T.Text)
  existingConfig <- newTVarIO False
  deployRequests <- newTVarIO (0 :: Int)
  deleteRequests <- newTVarIO (0 :: Int)
  missingStand <- newTVarIO False
  missingOnDelete <- newTVarIO False
  scheduledStarted <- newTVarIO ([] :: [T.Text])
  releaseScheduled <- newEmptyTMVarIO
  scheduledSnapshot <- newEmptyTMVarIO
  let http request respond = do
        void $ strictRequestBody request
        let path = pathInfo request
        case (requestMethod request, path) of
          ("GET", ["api", "jobservice", "task", key, "cancelled"]) -> do
            cancelled <- readTVarIO cancelNext
            saved <- readTVarIO statuses
            respond $ responseLBS status200 [("Content-Type", "application/json")] $ encode $ cancelled || lookup key saved == Just "cancelled"
          ("GET", ["api", "jobservice", "task", key, status]) -> do
            saved <- readTVarIO statuses
            respond $ responseLBS status200 [("Content-Type", "application/json")] $ encode $ lookup key saved == Just status
          ("POST", ["api", "jobservice", "message"]) -> do
            atomically $ modifyTVar' deployRequests (+1)
            respond $ responseLBS status200 [("Content-Type", "application/json")] "{\"key\":\"next-deploy\"}"
          ("POST", ["api", "jobservice", "task", key, status]) -> do
            atomically $ modifyTVar' statuses ((key,status):)
            respond $ responseLBS status200 [("Content-Type", "application/json")] "[]"
          ("GET", ["api", "deployment", "instances", instanceId]) -> do
            if "schedule-deploy-" `T.isPrefixOf` instanceId then do
              atomically $ modifyTVar' scheduledStarted (instanceId:)
              atomically $ readTMVar releaseScheduled
            else if "schedule-snapshot-" `T.isPrefixOf` instanceId then
              atomically $ void $ tryPutTMVar scheduledSnapshot ()
            else pure ()
            missing <- readTVarIO missingStand
            if missing then respond $ responseLBS status404 [("Content-Type", "application/json")] "{}"
            else do
              slow <- readTVarIO slowReads
              if slow then threadDelay 2_000_000 else pure ()
              state <- readTVarIO standState
              configured <- readTVarIO existingConfig
              respond $ responseLBS status200 [("Content-Type", "application/json")] $ encode $ object
                [ "title" .= ("test" :: T.Text), "parentTemplateId" .= (1 :: Int)
                , "state" .= state, "userId" .= ("user" :: T.Text)
                , "deployConfig" .= if configured then toJSON emptyDeployConfig else Null
                ]
          ("GET", ["api", "deployment", "deployments"]) ->
            respond $ responseLBS status200 [("Content-Type", "application/json")] "{\"pageSize\":100,\"total\":0,\"objects\":[]}"
          ("GET", ["api", "deployment", "deployments", "1"]) ->
            respond $ responseLBS status200 [("Content-Type", "application/json")] $ encode $ object
              [ "id" .= (1 :: Int), "owner" .= ("user" :: T.Text), "title" .= ("test" :: T.Text)
              , "vms" .= ([] :: [Value]), "availableVMs" .= ([] :: [T.Text])
              , "networks" .= ([] :: [Value]), "hiddenFor" .= ([] :: [T.Text])
              , "snapshot" .= object ["useAny" .= False, "deleteAny" .= False]
              , "criterions" .= ([] :: [Value]), "checkPolicy" .= object []
              ]
          ("PATCH", _) -> do
            atomically $ modifyTVar' patches (+1)
            missing <- readTVarIO missingStand
            respond $ responseLBS (if missing then status404 else status200) [("Content-Type", "application/json")] "[]"
          ("POST", ["api", "deployment", "instances", _, "log"]) -> do
            fails <- readTVarIO failReports
            missing <- readTVarIO missingStand
            respond $ responseLBS (if fails then status500 else if missing then status404 else status200) [("Content-Type", "application/json")] "[]"
          ("DELETE", _) -> do
            atomically $ modifyTVar' deleteRequests (+1)
            missing <- readTVarIO missingOnDelete
            respond $ responseLBS (if missing then status404 else status200) [("Content-Type", "application/json")] "[]"
          _ -> respond $ responseLBS status500 [("Content-Type", "application/json")]
                 (encode $ object ["type" .= ("injected" :: T.Text), "error" .= ("test failure" :: T.Text)])
  testWithApplication (pure http) $ \port ->
    bracket (R.connect R.defaultConnectInfo {R.connectPort=R.PortNumber $ read redisPort}) R.disconnect $ \redis ->
    bracket (openConnection' "127.0.0.1" (read amqpPort) "/" "guest" "guest") closeConnection $ \connection -> do
      manager <- newManager $ managerSetProxy noProxy defaultManagerSettings
      url <- parseBaseUrl $ "http://127.0.0.1:" <> show port
      token <- createTokenVar
      suffix <- randomIO :: IO Word64
      let queue = T.pack $ "jobservice-delivery-test-" <> show suffix
          retryQueue = queue <> "-retry"
          retryEx = queue <> "-retry-exchange"
          api = mkClientEnv manager url
          cfg = C.Config
            { C.logFunction = \_ _ _ _ -> pure ()
            , C.serviceCredentials=("test", "test")
            , C.authToken=token
            , C.authFunctions=TokenFunctions (const $ pure True) (pure $ Right "test")
            , C.authEnv=api, C.deploymentEnv=api, C.jobserviceApiEnv=api, C.clusterEnv=api
            , C.redisConnection=redis, C.deploySDNZone="test", C.rabbitConnection=connection
            , C.maxDeployments=1, C.taskExecutionTimeout=1, C.taskCleanupBudget=Nothing, C.taskStartedAt=Nothing, C.retryExchange=retryEx, C.retryDelayMs=5000
            }
      active <- newTVarIO 0
      let meta = JobserviceMessageMeta ("test-" <> T.pack (show suffix)) 1 Nothing (Just "user") Nothing
      bracket (openChannel connection) (\ch -> closeChannel ch `catch` \(_ :: AMQPException) -> pure ()) $ \channel -> do
        void $ declareQueue channel newQueue {queueName=queue}
        declareRetryTopology channel retryQueue retryEx "" queue
        lastDeferred <- newTVarIO Nothing
        qos channel 0 1 False
        failure <- newEmptyTMVarIO
        addChannelExceptionHandler channel $ \e -> atomically $ void $ tryPutTMVar failure (displayException e)
        deliveries <- newTQueueIO
        void $ consumeMsgs channel queue Ack $ \delivery -> atomically $ writeTQueue deliveries delivery
        let awaitDelivery = do
              received <- timeout 3_000_000 $ atomically $ readTQueue deliveries
              maybe (throwIO $ userError "delivery not received: missing acknowledgement") pure received
            awaitMatching body = do
              delivery@(msg,env) <- awaitDelivery
              if msgBody msg == body then pure delivery else ackEnv env >> awaitMatching body
            recordQueued body = case eitherDecode body of
              Right (JobserviceTask (Just key) _ _) -> atomically $ do
                saved <- readTVar statuses
                if lookup key saved == Nothing then writeTVar statuses ((key,"queued"):saved) else pure ()
              _ -> pure ()
            deliver label body = deliverWithFlag False label body
            deliverWithFlag redelivered label body = do
              putStrLn $ "CHECK delivery: " <> label
              recordQueued body
              void $ publishMsg channel "" queue newMsg {msgBody=body}
              (msg, env) <- awaitMatching body
              start <- getMonotonicTimeNSec
              processDelivery cfg active 1 (start, msg, env {envRedelivered=redelivered})
              retry <- getMsg channel Ack retryQueue
              forM_ retry $ ackEnv . snd
              atomically $ writeTVar lastDeferred $ fst <$> retry
              void $ publishMsg channel "" queue newMsg {msgBody="probe"}
              (_, probe) <- awaitMatching "probe"
              ackEnv probe
              readTVarIO active >>= checkTest (label <> ": capacity returned") . (==0)
              atomically (tryReadTMVar failure) >>= checkTest (label <> ": channel remains open (no duplicate ack)") . (==Nothing)
            job key message = encode $ JobserviceTask key (Just meta) message
        deliver "malformed" "not-json"
        deliver "invalid metadata" $ encode $ JobserviceTask Nothing Nothing JobserviceDeployInstance
        let messages = [JobserviceAllocateNode, JobserviceDeployInstance, JobserviceDestroyInstance,
                        JobservicePower True "*", JobserviceSnapshot "test" False "*" "", JobserviceRollback "test" "*", JobserviceRunChecks]
        forM_ (zip [1..] messages) $ \(n :: Int, message) -> do
          let key = "matrix-" <> T.pack (show n)
          deliver (show message) $ job (Just key) message
          saved <- readTVarIO statuses
          checkTest "handler terminal outcome recorded" $ (key, if message == JobserviceDestroyInstance then "completed" else "failed") `elem` saved
        atomically $ writeTVar existingConfig True
        deliver "checks without criteria finish successfully" $ job (Just "checks-empty") JobserviceRunChecks
        readTVarIO statuses >>= checkTest "empty checks complete" . elem ("checks-empty", "completed")
        atomically $ writeTVar existingConfig False >> writeTVar cancelNext True
        deliver "cancelled checks skip handler" $ job (Just "checks-cancelled") JobserviceRunChecks
        readTVarIO statuses >>= checkTest "checks cancellation recorded" . elem ("checks-cancelled", "cancelled")
        atomically $ writeTVar cancelNext False >> writeTVar slowReads True
        beforeCheckTimeout <- readTVarIO patches
        deliver "checks execution timeout" $ job (Just "checks-timeout") JobserviceRunChecks
        readTVarIO statuses >>= checkTest "checks execution deadline records failure" . elem ("checks-timeout", "failed")
        readTVarIO patches >>= checkTest "checks timeout preserves deployment state" . (==beforeCheckTimeout)
        atomically $ writeTVar slowReads False
        -- Allocation must never enqueue deployment for an already started or failed stand.
        forM_ ["deployed", "deploying", "destroying", "failed"] $ \state ->
          forM_ [False, True] $ \configured -> do
            atomically $ writeTVar standState state >> writeTVar existingConfig configured
            let key = "allocate-" <> state <> "-" <> T.pack (show configured)
            before <- readTVarIO deployRequests
            beforePatch <- readTVarIO patches
            deliver "allocation skips non-created stand" $ job (Just key) JobserviceAllocateNode
            readTVarIO deployRequests >>= checkTest "non-created allocation never requests deployment" . (==before)
            readTVarIO patches >>= checkTest "skipped allocation preserves stand state" . (==beforePatch)
            readTVarIO statuses >>= checkTest "skipped allocation finishes cleanly" . elem (key, "completed")
            -- The running-redelivery guard must respect the same state rule.
            let recoveredKey = "recovered-" <> key
            atomically $ modifyTVar' statuses ((recoveredKey, "running"):)
            deliverWithFlag True "allocation redelivery skips non-created stand" $ job (Just recoveredKey) JobserviceAllocateNode
            readTVarIO deployRequests >>= checkTest "allocation redelivery never requests deployment" . (==before)
            readTVarIO patches >>= checkTest "allocation redelivery preserves stand state" . (==beforePatch)
        atomically $ writeTVar standState "created" >> writeTVar existingConfig True
        beforeResume <- readTVarIO deployRequests
        deliver "allocation resumes created stand with config" $ job (Just "allocate-created-config") JobserviceAllocateNode
        readTVarIO deployRequests >>= checkTest "created configured allocation sends next stage once" . (==beforeResume+1)
        atomically $ writeTVar existingConfig False
        deliver "task without key" $ job Nothing $ JobserviceSnapshot "test" False "*" ""
        deliver "image update without key" $ encode $ JobserviceTask Nothing Nothing JobserviceUpdateUsedImages
        -- A duplicate waiting for a live owner times out without changing that owner's stand.
        forM_ [JobserviceDeployInstance, JobservicePower True "*", JobserviceSnapshot "test" False "*" "", JobserviceRollback "test" "*", JobserviceRunChecks] $ \message -> do
          let kind = case message of
                JobservicePower {} -> PowerLock
                JobserviceSnapshot {} -> SnapshotLock
                JobserviceRollback {} -> SnapshotLock
                JobserviceRunChecks {} -> CheckLock
                _ -> GenericLock
              key = BS.pack $ T.unpack $ jobserviceLockKey kind $ deploymentId meta
          void $ R.runRedis redis $ R.setex key 10 "other-owner"
          before <- readTVarIO patches
          deliver "held lock" $ job Nothing message
          readTVarIO lastDeferred >>= checkTest "busy task stored in retry queue" . maybe False (const True)
          readTVarIO patches >>= checkTest "deferral does not fail another owner's stand" . (==before)
          R.runRedis redis (R.get key) >>= checkTest "deferral preserves owner's lock" . (==Right (Just "other-owner"))
          void $ R.runRedis redis $ R.del [key]
        atomically $ writeTVar cancelNext True
        deliver "already cancelled" $ job (Just "cancelled") JobserviceDeployInstance
        readTVarIO statuses >>= checkTest "cancellation recorded" . elem ("cancelled", "cancelled")
        atomically $ writeTVar cancelNext False
        -- Terminal duplicates never repeat an already completed/failed operation.
        forM_ ["completed", "failed"] $ \status -> do
          let key = "terminal-" <> status
          atomically $ modifyTVar' statuses ((key,status):)
          before <- readTVarIO patches
          deliver "terminal duplicate" $ job (Just key) JobserviceDeployInstance
          readTVarIO patches >>= checkTest "terminal duplicate does not execute deployment" . (==before)
        -- A running redelivery must be failed for inspection, rather than redeployed.
        atomically $ modifyTVar' statuses (("interrupted","running"):)
        beforeRecovery <- readTVarIO patches
        deliverWithFlag True "interrupted redelivery" $ job (Just "interrupted") JobserviceDeployInstance
        readTVarIO patches >>= checkTest "interrupted attempt failed without entering deploy handler" . (==beforeRecovery+1)
        readTVarIO statuses >>= checkTest "interrupted task failed" . elem ("interrupted", "failed")
        forM_ ["deploying", "destroying"] $ \state -> do
          atomically $ writeTVar standState state
          before <- readTVarIO patches
          let key = "orphan-" <> state
          deliver "orphaned in-progress state" $ job (Just key) JobserviceDeployInstance
          readTVarIO patches >>= checkTest "orphaned in-progress stand marked failed" . (==before+1)
          readTVarIO statuses >>= checkTest "interruption always records failure" . elem (key, "failed")
        atomically $ writeTVar standState "destroying"
        beforeDestroy <- readTVarIO deleteRequests
        deliver "explicit destroy retry" $ job (Just "destroy-explicit") JobserviceDestroyInstance
        readTVarIO statuses >>= checkTest "new destroy task accepted in destroying state" . elem ("destroy-explicit", "completed")
        readTVarIO deleteRequests >>= checkTest "explicit destroy retry performs cleanup" . (==beforeDestroy+1)
        atomically $ modifyTVar' statuses (("destroy-redelivered", "running"):)
        deliverWithFlag True "running destroy redelivery" $ job (Just "destroy-redelivered") JobserviceDestroyInstance
        readTVarIO statuses >>= checkTest "running destroy redelivery resumes cleanup" . elem ("destroy-redelivered", "completed")
        readTVarIO deleteRequests >>= checkTest "redelivered destroy performs cleanup" . (==beforeDestroy+2)
        let destroyLock = BS.pack $ T.unpack $ jobserviceLockKey GenericLock $ deploymentId meta
        beforeLocked <- readTVarIO deleteRequests
        forM_ ["destroying", "deploying"] $ \state -> do
          atomically $ writeTVar standState state
          void $ R.runRedis redis $ R.setex destroyLock 10 "active-operation-owner"
          deliver "destroy waits for active operation" $ job (Just $ "destroy-locked-" <> state) JobserviceDestroyInstance
          readTVarIO deleteRequests >>= checkTest "destroy cannot bypass active deployment or destruction" . (==beforeLocked)
          R.runRedis redis (R.get destroyLock) >>= checkTest "waiting destroy preserves active lock" . (==Right (Just "active-operation-owner"))
          void $ R.runRedis redis $ R.del [destroyLock]
        atomically $ writeTVar standState "deploying"
        deliver "destroy allows deploying after lock release" $ job (Just "destroy-deploying") JobserviceDestroyInstance
        readTVarIO statuses >>= checkTest "deploying stand can be cleaned up once lock is free" . elem ("destroy-deploying", "completed")
        readTVarIO deleteRequests >>= checkTest "orphaned deploying stand deleted" . (==beforeLocked+1)
        atomically $ modifyTVar' statuses (("destroy-deploying-redelivery", "running"):)
        deliverWithFlag True "destroy redelivery allows deploying" $ job (Just "destroy-deploying-redelivery") JobserviceDestroyInstance
        readTVarIO statuses >>= checkTest "deploying cleanup redelivery completes" . elem ("destroy-deploying-redelivery", "completed")
        beforeMissing <- readTVarIO deleteRequests
        atomically $ writeTVar missingStand True
        deliver "already removed instance" $ job (Just "destroy-missing") JobserviceDestroyInstance
        atomically $ modifyTVar' statuses (("destroy-missing-redelivery", "running"):)
        deliverWithFlag True "already removed instance redelivery" $ job (Just "destroy-missing-redelivery") JobserviceDestroyInstance
        readTVarIO statuses >>= checkTest "missing instance cleanup completes" . elem ("destroy-missing", "completed")
        readTVarIO statuses >>= checkTest "missing instance redelivery completes" . elem ("destroy-missing-redelivery", "completed")
        readTVarIO deleteRequests >>= checkTest "missing instance does not issue another delete" . (==beforeMissing)
        deliver "obsolete queued deployment after destruction" $ job (Just "deploy-missing") JobserviceDeployInstance
        readTVarIO statuses >>= checkTest "obsolete deployment fails without restarting worker" . elem ("deploy-missing", "failed")
        atomically $ modifyTVar' statuses (("deploy-missing-redelivery", "running"):)
        deliverWithFlag True "obsolete running deployment after destruction" $ job (Just "deploy-missing-redelivery") JobserviceDeployInstance
        readTVarIO statuses >>= checkTest "obsolete deployment redelivery fails without restart loop" . elem ("deploy-missing-redelivery", "failed")
        atomically $ writeTVar missingStand False >> writeTVar missingOnDelete True >> writeTVar standState "destroying"
        deliver "instance disappears during deletion" $ job (Just "destroy-missing-on-delete") JobserviceDestroyInstance
        readTVarIO statuses >>= checkTest "delete 404 counts as completed cleanup" . elem ("destroy-missing-on-delete", "completed")
        atomically $ writeTVar missingOnDelete False >> writeTVar standState "created" >> writeTVar existingConfig False
        -- A delivered-but-not-started message remains executable after redelivery.
        beforeQueued <- readTVarIO patches
        deliverWithFlag True "queued redelivery" $ job (Just "queued-redelivery") JobserviceDeployInstance
        readTVarIO patches >>= checkTest "queued redelivery entered normal deploy handler" . (==beforeQueued+2)
        atomically $ writeTVar slowReads True
        deliver "slow operation" $ job (Just "deadline") JobserviceDeployInstance
        readTVarIO statuses >>= checkTest "slow operation reaches total deadline" . elem ("deadline", "failed")
        atomically $ writeTVar slowReads False
        let retryCfg = cfg {C.retryDelayMs=100, C.taskExecutionTimeout=5}
            receiveProcess runtimeCfg message env = do
              started <- getMonotonicTimeNSec
              processDelivery runtimeCfg active 1 (started, message, env)
            retryRoundtrip key message = do
              let body = job (Just key) message
              recordQueued body
              void $ publishMsg channel "" queue newMsg {msgBody=body}
              (original,env) <- awaitMatching body
              receiveProcess retryCfg original env
              readTVarIO statuses >>= checkTest "deferral does not mark queued task running" . ((==Just "queued") . lookup key)
              received <- timeout 3_000_000 $ atomically $ readTQueue deliveries
              maybe (throwIO $ userError "delayed retry not delivered back to main queue") pure received
        atomically $ writeTVar standState "destroying" >> writeTVar active 1
        beforeRetry <- readTVarIO deleteRequests
        (retryMsg,retryEnv) <- retryRoundtrip "delayed-destroy" JobserviceDestroyInstance
        atomically $ writeTVar active 0
        receiveProcess retryCfg retryMsg retryEnv
        readTVarIO deleteRequests >>= checkTest "delayed retry executes once capacity is free" . (==beforeRetry+1)
        readTVarIO statuses >>= checkTest "retried queued task completed" . elem ("delayed-destroy", "completed")
        atomically $ writeTVar active 1
        (cancelledMsg,cancelledEnv) <- retryRoundtrip "delayed-cancelled" JobserviceDestroyInstance
        atomically $ modifyTVar' statuses (("delayed-cancelled","cancelled"):)
        atomically $ writeTVar active 0
        receiveProcess retryCfg cancelledMsg cancelledEnv
        readTVarIO deleteRequests >>= checkTest "cancellation during delay prevents cleanup" . (==beforeRetry+1)
        -- Republished running redeliveries retain interruption detection.
        atomically $ writeTVar standState "created"
        let recoverKey = "delayed-interrupted"
            recoverBody = job (Just recoverKey) JobserviceDeployInstance
            heldKey = BS.pack $ T.unpack $ jobserviceLockKey GenericLock $ deploymentId meta
        atomically $ modifyTVar' statuses ((recoverKey,"running"):)
        void $ R.runRedis redis $ R.setex heldKey 10 "old-owner"
        void $ publishMsg channel "" queue newMsg {msgBody=recoverBody}
        (recoverMsg,recoverEnv) <- awaitMatching recoverBody
        receiveProcess retryCfg recoverMsg (recoverEnv {envRedelivered=True})
        (recoverCopy,recoverCopyEnv) <- awaitMatching recoverBody
        checkTest "redelivery metadata survives delayed transfer" $ previouslyRedelivered recoverCopy
        void $ R.runRedis redis $ R.del [heldKey]
        beforeRecover <- readTVarIO patches
        receiveProcess retryCfg recoverCopy recoverCopyEnv
        readTVarIO patches >>= checkTest "delayed interrupted deployment is not started again" . (==beforeRecover+1)
        readTVarIO statuses >>= checkTest "delayed interruption remains terminal failure" . elem (recoverKey,"failed")
        -- A confirmed retry copy plus an unacked original can coexist after a crash.
        -- Once the task completes, even the stale copy must not repeat the action.
        atomically $ writeTVar standState "destroying"
        let duplicateKey = "confirmed-duplicate"
            duplicateBody = job (Just duplicateKey) JobserviceDestroyInstance
        recordQueued duplicateBody
        beforeDuplicate <- readTVarIO deleteRequests
        void $ publishMsg channel "" queue newMsg {msgBody=duplicateBody}
        (firstMsg,firstEnv) <- awaitMatching duplicateBody
        publishConfirmed connection retryEx "" $ (annotateDelivery True firstMsg)
          {msgExpiration=Just "100",msgDeliveryMode=Just Persistent}
        -- Process the original; the confirmed copy is delivered afterward.
        receiveProcess retryCfg firstMsg firstEnv
        (duplicateMsg,duplicateEnv) <- awaitMatching duplicateBody
        receiveProcess retryCfg duplicateMsg duplicateEnv
        readTVarIO deleteRequests >>= checkTest "confirmed-handoff duplicate does not repeat destruction" . (==beforeDuplicate+1)
        -- An unroutable retry is not success, even if the broker positively confirms it.
        returned <- try $ publishConfirmed connection retryEx "unbound-route" newMsg {msgBody="unroutable"}
        checkTest "mandatory returned publication rejected" $ case returned of
          Left (_ :: WorkerFatal) -> True
          Right () -> False
        -- Outcome reporting failure must leave the original delivery for redelivery.
        atomically $ writeTVar failReports True
        let original = job (Just "report-failure") $ JobserviceSnapshot "test" False "*" ""
        void $ publishMsg channel "" queue newMsg {msgBody=original}
        (msg, env) <- awaitMatching original
        start <- getMonotonicTimeNSec
        failed <- try $ processDelivery cfg active 1 (start,msg,env)
        checkTest "reporting failure requires process restart" $ case failed of
          Left (_ :: WorkerFatal) -> True
          Right _ -> False
        closeChannel channel
        bracket (openChannel connection) closeChannel $ \recovered -> do
          delivery <- getMsg recovered Ack queue
          checkTest "unacknowledged delivery requeued after channel close" $ case delivery of
            Just (redelivered, _) -> msgBody redelivered == original
            Nothing -> False
          forM_ delivery $ ackEnv . snd
          void $ deleteQueue recovered retryQueue
          deleteExchange recovered retryEx
          void $ deleteQueue recovered queue
      -- Four execution workers, two deployment slots, ten deployments then a snapshot.
      let scheduledQueue = queue <> "-scheduled"
          scheduledRetry = scheduledQueue <> "-retry"
          scheduledExchange = scheduledQueue <> "-retry-exchange"
          scheduledCfg = cfg {C.maxDeployments=2, C.taskExecutionTimeout=15, C.retryExchange=scheduledExchange, C.retryDelayMs=30000}
          snapshotId = "schedule-snapshot-" <> T.pack (show suffix)
          deployIds = ["schedule-deploy-" <> T.pack (show suffix) <> "-" <> T.pack (show n) | n <- [1..10 :: Int]]
          scheduledJob key action = encode $ JobserviceTask (Just key)
            (Just $ meta {deploymentId=key}) action
      atomically $ writeTVar failReports False >> writeTVar standState "created" >> writeTVar active 0
      bracket (openChannel connection) closeChannel $ \channel -> do
        void $ declareQueue channel newQueue {queueName=scheduledQueue}
        declareRetryTopology channel scheduledRetry scheduledExchange "" scheduledQueue
        qos channel 0 4 False
        pending <- newTBQueueIO 4
        forM_ deployIds $ \key -> do
          atomically $ modifyTVar' statuses ((key,"queued"):)
          void $ publishMsg channel "" scheduledQueue newMsg {msgBody=scheduledJob key JobserviceDeployInstance}
        atomically $ modifyTVar' statuses ((snapshotId,"queued"):)
        void $ publishMsg channel "" scheduledQueue newMsg {msgBody=scheduledJob snapshotId $ JobserviceSnapshot "schedule" False "*" ""}
        void $ consumeMsgs channel scheduledQueue Ack $ \(message,envelope) -> do
          admitted <- getMonotonicTimeNSec
          atomically $ writeTBQueue pending (admitted,message,envelope)
        let brokerFailure = atomically retry
        A.withAsync (runPool 4 pending brokerFailure $ processDelivery scheduledCfg active) $ \pool -> do
          observed <- timeout 8_000_000 $ atomically $ readTMVar scheduledSnapshot
          checkTest "snapshot gets a worker while deployments are still running" $ observed == Just ()
          readTVarIO active >>= checkTest "two deployments still hold capacity at snapshot start" . (==2)
          started <- readTVarIO scheduledStarted
          checkTest "only two of ten deployments started" $ length started == 2
          (_, retryCount, _) <- declareQueue channel newQueue {queueName=scheduledRetry,queuePassive=True}
          checkTest "eight blocked deployments stored in RabbitMQ retry queue" $ retryCount == 8
          saved <- readTVarIO statuses
          checkTest "deferred deployments stay queued without a heartbeat" $
            all (\key -> lookup key saved == Just "queued") $ filter (`notElem` started) deployIds
          atomically $ putTMVar releaseScheduled ()
          finished <- timeout 8_000_000 $ atomically $ do
            saved' <- readTVar statuses
            check $ all (\key -> lookup key saved' == Just "failed") $ snapshotId:started
          checkTest "started fixture tasks finish and release workers" $ finished == Just ()
          A.cancel pool
        readTVarIO active >>= checkTest "scheduled workers release all deployment slots" . (==0)
        void $ deleteQueue channel scheduledRetry
        deleteExchange channel scheduledExchange
        void $ deleteQueue channel scheduledQueue
      -- Failed routing during deferral must not acknowledge its original.
      let failedQueue = queue <> "-handoff-failure"
          failedExchange = failedQueue <> "-unbound"
          failedKey = "failed-handoff"
          failedBody = encode $ JobserviceTask (Just failedKey) (Just meta) JobserviceDestroyInstance
          failedCfg = cfg {C.retryExchange=failedExchange}
      atomically $ modifyTVar' statuses ((failedKey,"queued"):)
      atomically $ writeTVar active 1
      bracket (openChannel connection) (\channel -> closeChannel channel `catch` \(_ :: AMQPException) -> pure ()) $ \channel -> do
        void $ declareQueue channel newQueue {queueName=failedQueue}
        declareExchange channel newExchange {exchangeName=failedExchange,exchangeType="direct"}
        void $ publishMsg channel "" failedQueue newMsg {msgBody=failedBody}
        original <- getMsg channel Ack failedQueue
        case original of
          Nothing -> throwIO $ userError "handoff fixture missing original"
          Just (message,envelope) -> do
            admitted <- getMonotonicTimeNSec
            failed <- try $ processDelivery failedCfg active 1 (admitted,message,envelope)
            checkTest "unroutable deferral propagates infrastructure failure" $ case failed of
              Left (_ :: WorkerFatal) -> True
              Right () -> False
        readTVarIO statuses >>= checkTest "failed handoff leaves task queued" . ((==Just "queued") . lookup failedKey)
        closeChannel channel
        bracket (openChannel connection) closeChannel $ \recovered -> do
          restored <- getMsg recovered Ack failedQueue
          checkTest "failed handoff original redelivered after channel close" $ case restored of
            Just (message,_) -> msgBody message == failedBody
            Nothing -> False
          forM_ restored $ ackEnv . snd
          void $ deleteQueue recovered failedQueue
          deleteExchange recovered failedExchange
      atomically $ writeTVar active 0
      putStrLn "PASS: real delivery acknowledgements, all task types, locks, timeout, cancellation and reporting failure"

main :: IO ()
main = do
  coreTests
  redisPort <- lookupEnv "JOBSERVICE_TEST_REDIS_PORT"
  maybe (putStrLn "SKIP: Redis integration (set JOBSERVICE_TEST_REDIS_PORT)") redisTests redisPort
  amqpPort <- lookupEnv "JOBSERVICE_TEST_AMQP_PORT"
  case (redisPort, amqpPort) of
    (Just redis, Just broker) -> deliveryTests redis broker
    _ -> putStrLn "SKIP: delivery integration (requires both test ports)"
  maybe (putStrLn "SKIP: RabbitMQ integration (set JOBSERVICE_TEST_AMQP_PORT; broker consumer_timeout=5000)") amqpTests amqpPort
