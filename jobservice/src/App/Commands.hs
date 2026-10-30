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
module App.Commands
  ( runCommand
  ) where

import           Api.Keycloak.Token
import           App.Types
import           Auth.Token
import           Config
import           Control.Concurrent.STM
import           Control.Exception      (SomeException, catch, displayException,
                                         finally, throwIO)
import           Control.Monad          (void, when)
import           Control.Monad.IO.Class
import           Control.Monad.Logger
import           Data.Functor           ((<&>))
import           Data.Maybe
import           Data.Text              (Text, pack)
import           GHC.Clock              (getMonotonicTimeNSec)
import           Handler.Task           (processDelivery)
import           Network.AMQP
import           Pool                   (runPool)
import           RabbitMQ               (declareRetryTopology)
import           Redis.Environment
import           Servant.Client
import           Service.Config
import           Service.Environment
import           System.Environment     (lookupEnv)
import           System.Exit
import           Task                   (WorkerFatal (..), withinCleanupBudget)

setting :: String -> Int -> Int -> IO Int
setting name fallback upper = do
  raw <- lookupEnv name
  either (throwIO . WorkerFatal) pure $ positiveSetting name fallback upper raw

runCommand :: AppOpts -> IO ()
runCommand opts = runServer opts `catch` \(e :: SomeException) -> do
  putStrLn $ "[Error] jobservice exiting: " <> displayException e
  exitFailure

runServer :: AppOpts -> IO ()
runServer AppOpts { debugOn=debug } = do
  debugEnv <- lookupEnv "DEBUG" <&> fmap (== "1")
  let logFunction = if debug || debugEnv == Just True then defaultLogF else filterLogF LevelInfo

  redis <- redisConnectionFromEnv
  when (isNothing redis) $ do
    flip runLoggingT logFunction $ $(logError) "Failed to build Redis connection"
    exitWith (ExitFailure 1)
  deployZone <- runLoggingT
    (requireEnv "DEPLOY_SDN_ZONE" ($(logError) "DEPLOY_SDN_ZONE is not set" >> (liftIO . exitWith) (ExitFailure 1))) logFunction
  creds <- runLoggingT requireKeycloakClient logFunction
  tokenV <- createTokenVar
  (authUrl, authManager) <- runLoggingT (requireServiceEnv AuthService) logFunction
  (depUrl, depManager) <- runLoggingT (requireServiceEnv DeploymentService) logFunction
  (jobserviceUrl, jobserviceManager) <- runLoggingT (requireServiceEnv JobserviceAPI) logFunction
  (clusterUrl, clusterManager) <- runLoggingT (requireServiceEnv ClusterManager) logFunction
  (lokiUrl, lokiManager) <- runLoggingT (requireServiceEnv Loki) logFunction

  threadsAmount <- setting "THREADS_AMOUNT" 4 65535
  concurrentDeployments <- setting "CONCURRENT_DEPLOYMENTS" 2 maxBound
  executionTimeout <- setting "TASK_EXECUTION_TIMEOUT" 3600 (maxBound `div` 1_000_000)
  retryDelay <- setting "TASK_RETRY_DELAY" 5 (maxBound `div` 1000)
  amqpConn <- runLoggingT (requireRabbitMQCreds openConnection') logFunction
  brokerFailure <- newEmptyTMVarIO
  let notifyFailure reason = atomically $ void $ tryPutTMVar brokerFailure reason
  addConnectionClosedHandler amqpConn True $ notifyFailure "RabbitMQ connection closed"
  flip finally (withinCleanupBudget $ closeConnection amqpConn) $ do
   channel <- openChannel amqpConn
   addChannelExceptionHandler channel $ notifyFailure . ("RabbitMQ channel failed: " <>) . displayException
   qos channel 0 (fromIntegral threadsAmount) False
   (queue, _, _) <- declareQueue channel newQueue { queueName = "jobserviceQueue" }
   declareExchange channel newExchange { exchangeName = "jobserviceExchange", exchangeType = "direct" }
   bindQueue channel "jobserviceQueue" "jobserviceExchange" ""
   declareRetryTopology channel "jobserviceRetryQueue" "jobserviceRetryExchange" "jobserviceExchange" ""

   let config = Config { serviceCredentials=creds
     , logFunction=logFunction
     , authToken=tokenV
     , authEnv=mkClientEnv authManager authUrl
     , deploymentEnv=mkClientEnv depManager depUrl
     , authFunctions=genericTokenFunctions logFunction creds (mkClientEnv authManager authUrl)
     , redisConnection=fromJust redis
     , deploySDNZone=pack deployZone
     , jobserviceApiEnv=mkClientEnv jobserviceManager jobserviceUrl
     , clusterEnv=mkClientEnv clusterManager clusterUrl
     , rabbitConnection=amqpConn
     , maxDeployments = concurrentDeployments
     , taskExecutionTimeout = executionTimeout
     , taskCleanupBudget = Nothing
     , taskStartedAt = Nothing
     , retryExchange = "jobserviceRetryExchange"
     , retryDelayMs = retryDelay * 1000
     , lokiEnv=mkClientEnv lokiManager lokiUrl
     }
   active <- newTVarIO 0
   tasks <- newTBQueueIO $ fromIntegral threadsAmount
   void $ consumeMsgs channel queue Ack $ \(msg, env) -> do
     admitted <- getMonotonicTimeNSec
     atomically $ writeTBQueue tasks (admitted, msg, env)
   flip runLoggingT logFunction $ $(logInfo) $ "Starting server! TASK_EXECUTION_TIMEOUT=" <> pack (show executionTimeout)
     <> " TASK_RETRY_DELAY=" <> pack (show retryDelay)
   let failed = atomically (takeTMVar brokerFailure) >>= throwIO . WorkerFatal
   runPool threadsAmount tasks failed $ processDelivery config active
