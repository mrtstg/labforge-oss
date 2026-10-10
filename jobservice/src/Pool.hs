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
module Pool
  ( runPool
  , withDeploymentSlot
  , supervise
  ) where

import qualified Control.Concurrent.Async as A
import           Control.Concurrent.STM
import           Control.Exception        (bracket_, throwIO)
import           Control.Monad            (forever, void)
import           Task                     (TaskDeferred(..), WorkerFatal(..))

-- The caller owns the bounded queue and RabbitMQ prefetch configuration.
runPool :: Int -> TBQueue a -> IO () -> (Int -> a -> IO ()) -> IO ()
runPool threads tasks brokerFailure callback =
  supervise brokerFailure $ map worker [1..threads]
  where
    worker n = forever $ atomically (readTBQueue tasks) >>= callback n

withDeploymentSlot :: TVar Int -> Int -> IO a -> IO a
withDeploymentSlot active limit = bracket_
  (atomically $ do
    n <- readTVar active
    if n >= limit then throwSTM $ TaskDeferred "deployment capacity" else writeTVar active (n + 1))
  (atomically $ modifyTVar' active (subtract 1))

supervise :: IO () -> [IO ()] -> IO ()
supervise brokerFailure workers = A.race_ brokerFailure $
  void $ A.mapConcurrently (\worker -> worker >> throwIO (WorkerFatal "Worker unexpectedly stopped")) workers
