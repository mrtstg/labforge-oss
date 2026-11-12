{-# LANGUAGE LambdaCase        #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards   #-}
module Deployment.Models.Connection
  ( DeploymentConnectionCredentials(..)
  , DeploymentConnectionType(..)
  , DeploymentConnection(..)
  , DeploymentConnectionCreate(..)
  , DeploymentConnectionPatch(..)
  ) where

import           Data.Aeson
import           Data.Text  (Text)

data DeploymentConnectionType = RDPConnection | VNCConnection | SSHConnection deriving (Show, Eq, Ord)

instance FromJSON DeploymentConnectionType where
  parseJSON = withText "DeploymentConnectionType" $ \case
    "rdp" -> pure RDPConnection
    "vnc" -> pure VNCConnection
    "ssh" -> pure SSHConnection
    _other -> fail "Invalid DeploymentConnectionType value!"

instance ToJSON DeploymentConnectionType where
  toJSON RDPConnection = String "rdp"
  toJSON VNCConnection = String "vnc"
  toJSON SSHConnection = String "ssh"

data DeploymentConnectionPatch = DeploymentConnectionPatch
  { connectionPatchName        :: !(Maybe Text)
  , connectionPatchCredentials :: !(Maybe DeploymentConnectionCredentials)
  } deriving (Show, Eq, Ord)

instance ToJSON DeploymentConnectionPatch where
  toJSON (DeploymentConnectionPatch { .. }) = object
    [ "name" .= connectionPatchName
    , "credentials" .= connectionPatchCredentials
    ]

instance FromJSON DeploymentConnectionPatch where
  parseJSON = withObject "DeploymentConnectionPatch" $ \v -> DeploymentConnectionPatch
    <$> v .:? "name"
    <*> v .:? "credentials"

data DeploymentConnectionCreate = DeploymentConnectionCreate
  { reqConnectionName :: !Text
  , reqCredentials    :: !DeploymentConnectionCredentials
  } deriving (Show, Eq, Ord)

instance FromJSON DeploymentConnectionCreate where
  parseJSON = withObject "DeploymentConnectionCreate" $ \v -> DeploymentConnectionCreate
    <$> v .: "name"
    <*> v .: "credentials"

instance ToJSON DeploymentConnectionCreate where
  toJSON (DeploymentConnectionCreate { .. }) = object
    [ "name" .= reqConnectionName
    , "credentials" .= reqCredentials
    ]

data DeploymentConnection = DeploymentConnection
  { connectionId          :: !Int
  , connectionName        :: !Text
  , connectionOwnerId     :: !Text
  , connectionCredentials :: !(Maybe DeploymentConnectionCredentials)
  } deriving (Show, Eq, Ord)

instance ToJSON DeploymentConnection where
  toJSON (DeploymentConnection { .. }) = object
    [ "id" .= connectionId
    , "name" .= connectionName
    , "ownerId" .= connectionOwnerId
    , "credentials" .= connectionCredentials
    ]

instance FromJSON DeploymentConnection where
  parseJSON = withObject "DeploymentConnection" $ \v -> DeploymentConnection
    <$> v .: "id"
    <*> v .: "name"
    <*> v .: "ownerId"
    <*> v .:? "credentials"

data DeploymentConnectionCredentials = DeploymentConnectionCredentials
  { connectionType          :: !DeploymentConnectionType
  , connectionHostname      :: !Text
  , connectionPort          :: !Int
  , connectionUsername      :: !Text
  , connectionPassword      :: !Text
  , connectionDomain        :: !Text
  , connectionRemoteApp     :: !Text
  , connectionRemoteAppArgs :: !Text
  , connectionRemoteAppDir  :: !Text
  } deriving (Show, Eq, Ord)

instance ToJSON DeploymentConnectionCredentials where
  toJSON (DeploymentConnectionCredentials { .. }) = object
    [ "protocol" .= connectionType
    , "hostname" .= connectionHostname
    , "port" .= connectionPort
    , "username" .= connectionUsername
    , "password" .= connectionPassword
    , "domain" .= connectionDomain
    , "remoteApp" .= connectionRemoteApp
    , "remoteAppArgs" .= connectionRemoteAppArgs
    , "remoteAppDir" .= connectionRemoteAppDir
    ]

instance FromJSON DeploymentConnectionCredentials where
  parseJSON = withObject "DeploymentConnection" $ \v -> DeploymentConnectionCredentials
    <$> v .: "protocol"
    <*> v .: "hostname"
    <*> v .: "port"
    <*> v .:? "username" .!= ""
    <*> v .:? "password" .!= ""
    <*> v .:? "domain" .!= ""
    <*> v .:? "remoteApp" .!= ""
    <*> v .:? "remoteAppArgs" .!= ""
    <*> v .:? "remoteAppDir" .!= ""
