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
module Task
  ( TaskOutcome(..)
  , WorkerFatal(..)
  , TaskDeferred(..)
  , runTaskFor
  , runTaskOutcomeFor
  , runTaskOnStart
  , raceCancellation
  , CleanupBudget
  , newCleanupBudget
  , withinTaskCleanup
  , withinCleanupBudget
  ) where

import           Control.Concurrent       (threadDelay)
import qualified Control.Concurrent.Async as A
import           Control.Concurrent.STM
import           Control.Exception
import           Data.Text                (Text)
import           Data.Word                (Word64)
import           GHC.Clock                (getMonotonicTimeNSec)
import           Network.AMQP             (AMQPException)

data WorkerFatal = WorkerFatal String deriving Show
instance Exception WorkerFatal

data TaskDeferred = TaskDeferred Text deriving Show
instance Exception TaskDeferred

data TaskOutcome = Completed | Cancelled | TimedOut | Deferred Text | TaskFailed SomeException
  deriving Show

-- Infrastructure failures and asynchronous cancellation must reach the supervisor.
tryTask :: IO a -> IO (Either SomeException a)
tryTask = tryJust $ \e ->
  if isAsync e || isFatal e || isAMQP e then Nothing else Just e
  where
    isAsync e = case fromException e :: Maybe SomeAsyncException of
      Just _ -> True
      Nothing -> False
    isFatal e = case fromException e :: Maybe WorkerFatal of
      Just _ -> True
      Nothing -> False
    isAMQP e = case fromException e :: Maybe AMQPException of
      Just _ -> True
      Nothing -> False

-- The caller subtracts time already spent in the admission queue.
-- race waits for the losing action's finalizers before returning an outcome.
runTaskFor :: Int -> Maybe (IO ()) -> IO () -> IO TaskOutcome
runTaskFor budget monitor action = runTaskOutcomeFor budget $ raceCancellation monitor action

raceCancellation :: Maybe (IO ()) -> IO () -> IO TaskOutcome
raceCancellation Nothing action = action >> pure Completed
raceCancellation (Just watch) action = do
  result <- A.race watch action
  pure $ either (const Cancelled) (const Completed) result

runTaskOutcomeFor :: Int -> IO TaskOutcome -> IO TaskOutcome
runTaskOutcomeFor budget action
  | budget <= 0 = pure TimedOut
  | otherwise = finishTask <$> A.race (threadDelay budget) (tryTask action)

finishTask :: Either () (Either SomeException TaskOutcome) -> TaskOutcome
finishTask (Left ()) = TimedOut
finishTask (Right (Left e)) = case fromException e of
  Just (TaskDeferred reason) -> Deferred reason
  Nothing -> TaskFailed e
finishTask (Right (Right outcome)) = outcome

-- Deferred work has not started its execution clock. Admission is still bounded
-- so unavailable APIs or token issuance cannot leave a worker blocked forever.
runTaskOnStart :: Int -> TVar (Maybe Word64) -> IO TaskOutcome -> IO TaskOutcome
runTaskOnStart budget started action = finishTask <$> A.race deadline (tryTask action)
  where
    waitForStart = atomically $ readTVar started >>= maybe retry pure
    deadline = do
      admitted <- A.race waitForStart (threadDelay budget)
      began <- case admitted of
        Left value -> pure value
        Right () -> do
          value <- readTVarIO started
          maybe (throwIO $ WorkerFatal "Task admission exceeded its time allowance") pure value
      now <- getMonotonicTimeNSec
      threadDelay $ max 0 $ budget - fromIntegral ((now - began) `div` 1000)

-- Share one 60-second allowance across failure reporting, lease release and ack.
type CleanupBudget = TVar (Maybe Word64)

newCleanupBudget :: IO CleanupBudget
newCleanupBudget = newTVarIO Nothing

withinTaskCleanup :: CleanupBudget -> IO a -> IO a
withinTaskCleanup budget action = do
  now <- getMonotonicTimeNSec
  deadline <- atomically $ do
    current <- readTVar budget
    case current of
      Just end -> pure end
      Nothing -> do
        let end = now + 60_000_000_000
        writeTVar budget $ Just end
        pure end
  if now >= deadline then throwIO $ WorkerFatal "Task finalization exceeded 60 seconds" else do
    result <- A.race (threadDelay $ fromIntegral $ (deadline - now) `div` 1000) action
    either (const $ throwIO $ WorkerFatal "Task finalization exceeded 60 seconds") pure result

withinCleanupBudget :: IO a -> IO a
withinCleanupBudget action = do
  budget <- newCleanupBudget
  withinTaskCleanup budget action
