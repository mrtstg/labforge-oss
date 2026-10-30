{-# LANGUAGE OverloadedStrings #-}
module Loki.Client (sendLokiLogStream) where

import           Data.Aeson
import           Data.Proxy
import           Loki.Models.Log
import           Loki.Schema
import           Servant.API.ContentTypes
import           Servant.Client

api :: Proxy LokiAPI
api = Proxy

sendLokiLogRaw = client api

sendLokiLogStream :: (ToJSON m) => [LokiLogStream m] -> ClientM NoContent
sendLokiLogStream = sendLokiLogRaw . (\x -> object ["streams" .= x]) . toJSON
