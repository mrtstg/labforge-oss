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
module RabbitMQ
  ( declareRetryTopology
  , publishConfirmed
  , deferDelivery
  , annotateDelivery
  , previouslyRedelivered
  ) where

import           Control.Concurrent.STM
import           Control.Exception      (bracket, throwIO)
import           Control.Monad          (void)
import qualified Data.IntSet            as IS
import qualified Data.Map.Strict        as M
import           Data.Text              (Text, pack)
import qualified Data.Text.Encoding     as TE
import           Network.AMQP
import           Network.AMQP.Types     (FieldTable(..), FieldValue(..))
import           Task                   (WorkerFatal(..))

-- Quorum at-least-once dead lettering confirms the second hop to the ready queue.
-- No worker consumes this queue; RabbitMQ schedules expired messages itself.
declareRetryTopology :: Channel -> Text -> Text -> Text -> Text -> IO ()
declareRetryTopology channel queue exchange destination routing = do
  declareExchange channel newExchange
    {exchangeName=exchange, exchangeType="direct", exchangeDurable=True}
  void $ declareQueue channel newQueue
    { queueName=queue, queueDurable=True
    , queueHeaders=FieldTable $ M.fromList
      [ ("x-queue-type", FVString "quorum")
      , ("x-dead-letter-strategy", FVString "at-least-once")
      , ("x-overflow", FVString "reject-publish")
      , ("x-dead-letter-exchange", FVString $ bytes destination)
      , ("x-dead-letter-routing-key", FVString $ bytes routing)
      ]
    }
  bindQueue channel queue exchange ""
  where bytes = TE.encodeUtf8

-- One dedicated channel per handoff isolates confirmation sequence numbers.
-- The installed client invokes return listeners before processing the confirm.
publishConfirmed :: Connection -> Text -> Text -> Message -> IO ()
publishConfirmed connection exchange routing message = bracket
  (openChannel connection) closeChannel $ \channel -> do
    returned <- newTVarIO False
    addReturnListener channel $ \_ -> atomically $ writeTVar returned True
    confirmSelect channel False
    sequenceNumber <- publishMsg' channel exchange routing True message
    result <- waitForConfirmsUntil channel 5_000_000
    unroutable <- readTVarIO returned
    case (sequenceNumber, result) of
      (Just n, Complete (acked, nacked))
        | not unroutable && IS.member n acked && IS.null nacked -> pure ()
      _ -> throwIO $ WorkerFatal $ "Retry publication was not confirmed or routed: " <> show result

deferDelivery :: Connection -> Text -> Int -> Message -> Envelope -> IO ()
deferDelivery connection exchange delayMs message envelope = do
  publishConfirmed connection exchange "" message
    { msgExpiration=Just $ pack $ show delayMs
    , msgDeliveryMode=Just Persistent
    , msgUserID=Nothing
    }
  -- Never ack the original until the broker has accepted the retry copy.
  ackEnv envelope

headers :: Message -> M.Map Text FieldValue
headers message = case msgHeaders message of
  Just (FieldTable values) -> values
  Nothing -> M.empty

previouslyRedelivered :: Message -> Bool
previouslyRedelivered message = M.lookup "x-jobservice-redelivered" (headers message) == Just (FVBool True)

-- Preserve interruption detection through deliberate republishing: RabbitMQ
-- treats a retry publication as a new delivery and clears its redelivery flag.
annotateDelivery :: Bool -> Message -> Message
annotateDelivery redelivered message = message
  {msgHeaders=Just $ FieldTable $ M.insert "x-jobservice-redelivered" (FVBool recovered) $ headers message}
  where recovered = redelivered || previouslyRedelivered message
