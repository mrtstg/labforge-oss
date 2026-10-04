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
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE OverloadedStrings     #-}
{-# LANGUAGE RecordWildCards       #-}
module Proxmox.Deploy.Models.Config.Template (ConfigTemplate(..), envFileParser) where

import           Data.Aeson
import qualified Data.Aeson.KeyMap as KM
import qualified Data.Map          as M
import           Data.Maybe
import qualified Data.Text         as T
import           Parsers
import           Servant.Multipart
import           Text.Read         (readMaybe)

data ConfigTemplate = ConfigTemplate
  { configTemplateName       :: !String
  , configTemplateID         :: !Int
  , configTemplateEnvPath    :: !String
  , configTemplateDefaultEnv :: !(M.Map String String)
  } deriving (Show, Eq, Ord)

instance FromMultipart Mem ConfigTemplate where
  fromMultipart form = ConfigTemplate
    <$> fmap T.unpack (lookupInput "name" form)
    <*> f (lookupInput "id" form)
    <*> defWrapper (T.unpack <$> lookupInput "envPath" form) ""
    <*> fmap envStringParser (defWrapper (lookupInput "env" form) "") where
      defWrapper (Left _) v  = Right v
      defWrapper (Right v) _ = Right v
      f :: Either String T.Text -> Either String Int
      f (Left e) = Left e
      f (Right n) = case (readMaybe . T.unpack) n of
        Nothing  -> Left "ID value is not a number"
        (Just v) -> Right v

instance FromJSON ConfigTemplate where
  parseJSON = withObject "ConfigTemplate" $ \v -> ConfigTemplate
    <$> v .: "name"
    <*> v .: "id"
    <*> nonEmptyDefaultStringParser "/usr/bin/env" (KM.lookup "envPath" v)
    <*> envFileParser (KM.lookup "env" v)

envPairParser :: (T.Text, Value) -> (String, String)
envPairParser (key, String value) = (T.unpack key, T.unpack value)
envPairParser (key, _otherType)   = (T.unpack key, "")

envStringPairParser :: T.Text -> Maybe (String, String)
envStringPairParser v = case T.splitOn "=" v of
  ("":_)       -> Nothing
  [_, ""]      -> Nothing
  [key, value] -> pure (T.unpack . T.strip $ key, T.unpack value)
  [_]          -> Nothing
  []           -> Nothing
  (key:manyV)  -> pure (T.unpack . T.strip $ key, T.unpack $ T.intercalate "=" manyV)

envStringParser :: T.Text -> M.Map String String
envStringParser = M.fromList . mapMaybe envStringPairParser . T.splitOn "\n" . T.strip

envFileParser :: MonadFail f => Maybe Value -> f (M.Map String String)
envFileParser (Just (Object v)) = pure $ (M.fromList . map envPairParser . M.toList . KM.toMapText) v
envFileParser (Just (String v)) = pure $ envStringParser v
envFileParser Nothing           = pure M.empty
envFileParser (Just _otherType) = pure M.empty

instance ToJSON ConfigTemplate where
  toJSON (ConfigTemplate { .. }) = object
    [ "name" .= configTemplateName
    , "id" .= configTemplateID
    , "envPath" .= configTemplateEnvPath
    , "env" .= configTemplateDefaultEnv
    ]
