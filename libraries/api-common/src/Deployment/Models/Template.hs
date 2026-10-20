{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards   #-}
module Deployment.Models.Template
  ( DeploymentImagePatch(..)
  ) where

import           Data.Aeson
import qualified Data.Aeson.KeyMap                     as KM
import qualified Data.Map                              as M
import           Data.Text                             (Text)
import           Proxmox.Deploy.Models.Config.Template

data DeploymentImagePatch = DeploymentImagePatch
  { imagePatchEnvPath    :: !(Maybe Text)
  , imagePatchDefaultEnv :: !(Maybe (M.Map String String))
  } deriving (Show, Eq, Ord)

maybeWrapper Nothing _     = pure Nothing
maybeWrapper (Just Null) _ = pure Nothing
maybeWrapper (Just v) p    = pure $ p (Just v)

instance FromJSON DeploymentImagePatch where
  parseJSON = withObject "DeploymentImagePatch" $ \v -> DeploymentImagePatch
    <$> v .:? "envPath"
    <*> maybeWrapper (KM.lookup "env" v) envFileParser

instance ToJSON DeploymentImagePatch where
  toJSON (DeploymentImagePatch { .. }) = object
    [ "envPath" .= imagePatchEnvPath
    , "env" .= imagePatchDefaultEnv
    ]
