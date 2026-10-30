{-# LANGUAGE LambdaCase        #-}
{-# LANGUAGE OverloadedStrings #-}
module Loki.Models.Log
  ( LokiLogRecord(..)
  , LokiLogStream(..)
  , LokiLogLevel(..)
  ) where

import           Data.Aeson
import           Data.Int
import qualified Data.Map    as M
import           Data.Maybe
import qualified Data.Text   as T
import           Data.Vector

data LokiLogStream m = LokiLogStream (M.Map T.Text T.Text) [LokiLogRecord m] deriving (Show, Eq, Ord)

instance (ToJSON m) => ToJSON (LokiLogStream m) where
  toJSON (LokiLogStream meta logs) = object ["stream" .= meta, "values" .= logs]

data LokiLogRecord m = LokiLogRecord Int64 T.Text (Maybe m) deriving (Show, Eq, Ord)

instance (ToJSON m) => ToJSON (LokiLogRecord m) where
  toJSON (LokiLogRecord ts msg meta) = (Array . fromList) $ [(String . T.pack . show) ts, String msg] <> [toJSON $ fromJust meta | isJust meta]

data LokiLogLevel = Trace | Debug | Info | Warn | Error | Critical | Fatal deriving (Eq, Ord)

instance Show LokiLogLevel where
  show Trace                 = "trace"
  show Debug                 = "debug"
  show Info                  = "info"
  show Warn                  = "warn"
  show Loki.Models.Log.Error = "error"
  show Critical              = "critical"
  show Fatal                 = "fatal"

instance ToJSON LokiLogLevel where
  toJSON = String . T.pack . show

instance FromJSON LokiLogLevel where
  parseJSON = withText "LokiLogLevel" $ \case
    "trace" -> pure Trace
    "debug" -> pure Debug
    "info" -> pure Info
    "warn" -> pure Warn
    "warning" -> pure Warn
    "error" -> pure Loki.Models.Log.Error
    "critical" -> pure Critical
    "fatal" -> pure Fatal
    _anyOther -> fail $ "Invalid loki log level value: " <> T.unpack _anyOther
