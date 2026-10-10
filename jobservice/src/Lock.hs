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
module Lock
  ( withLease
  , withLeaseOwned
  , withLeaseUsing
  ) where

import           Control.Concurrent       (threadDelay)
import qualified Control.Concurrent.Async as A
import           Control.Exception        (bracket_, throwIO)
import           Control.Monad            (unless)
import qualified Data.ByteString.Char8    as BS
import           Data.Text                (pack)
import           Data.Word                (Word64)
import qualified Database.Redis           as R
import           System.Random            (randomIO)
import           Task                     (TaskDeferred(..), WorkerFatal(..), withinCleanupBudget)

-- UUID-sized random ownership tokens avoid collisions between processes and
-- prevent a stale finalizer from deleting a subsequent owner's lock.
withLease :: R.Connection -> BS.ByteString -> Int -> IO a -> IO a
withLease connection key seconds action = withLeaseOwned connection key seconds $ const action

withLeaseOwned :: R.Connection -> BS.ByteString -> Int -> (IO Bool -> IO a) -> IO a
withLeaseOwned = withLeaseUsing withinCleanupBudget

withLeaseUsing :: (IO () -> IO ()) -> R.Connection -> BS.ByteString -> Int -> (IO Bool -> IO a) -> IO a
withLeaseUsing cleanup connection key seconds action = do
  a <- randomIO :: IO Word64
  b <- randomIO :: IO Word64
  let token = BS.pack $ show a <> ":" <> show b
      acquire = do
        result <- R.runRedis connection $ R.setOpts key token
          (R.SetOpts (Just $ fromIntegral seconds) Nothing (Just R.Nx))
        case result of
          Right R.Ok -> pure ()
          Left (R.Bulk Nothing) -> throwIO $ TaskDeferred $ "Redis lock " <> pack (BS.unpack key)
          other -> throwIO $ WorkerFatal $ "Redis lock acquisition failed: " <> show other
      release = cleanup $ do
        result <- R.runRedis connection $ R.eval
          "if redis.call('get', KEYS[1]) == ARGV[1] then return redis.call('del', KEYS[1]) else return 0 end"
          [key] [token] :: IO (Either R.Reply Integer)
        case result of
          Right _ -> pure ()
          Left e -> throwIO $ WorkerFatal $ "Redis lock release failed: " <> show e
      owns = do
        result <- R.runRedis connection $ R.get key
        case result of
          Right current -> pure $ current == Just token
          Left e -> throwIO $ WorkerFatal $ "Redis ownership check failed: " <> show e
      renew = do
        threadDelay $ seconds * 1_000_000 `div` 3
        result <- R.runRedis connection $ R.eval
          "if redis.call('get', KEYS[1]) == ARGV[1] then return redis.call('expire', KEYS[1], ARGV[2]) else return 0 end"
          [key] [token, BS.pack $ show seconds] :: IO (Either R.Reply Integer)
        unless (result == Right 1) $ throwIO $ userError $ "Redis lock ownership lost: " <> BS.unpack key <> ": " <> show result
        renew
  bracket_ acquire release $ do
    result <- A.race renew $ action owns
    either (const $ throwIO $ WorkerFatal "Redis lease monitor unexpectedly stopped") pure result
