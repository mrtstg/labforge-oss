{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards   #-}
module Proxmox.Models.Agent
  ( ProxmoxAgentCommand(..)
  , ProxmoxAgentInfo(..)
  , ProxmoxExecRequest(..)
  , ProxmoxPIDWrapper(..)
  , ProxmoxExecResponse(..)
  , ProxmoxFileWriteRequest(..)
  , agentEnabledCommands
  , encodeFileRequest
  ) where

import           Data.Aeson
import qualified Data.Aeson.KeyMap         as KM
import           Data.Text                 (Text)
import           Data.Text.Encoding.Base64
import           Proxmox.Utils.Parsers

agentEnabledCommands :: ProxmoxAgentInfo -> [ProxmoxAgentCommand]
agentEnabledCommands (ProxmoxAgentInfo { supportedCommands = commands }) = filter agentCommandEnabled commands

data ProxmoxFileWriteRequest = ProxmoxFileWriteRequest
  { fileContent :: !Text
  , filePath    :: !FilePath
  , fileEncode  :: !Bool
  } deriving (Show, Eq, Ord)

encodeFileRequest :: ProxmoxFileWriteRequest -> ProxmoxFileWriteRequest
encodeFileRequest o = o { fileContent = (encodeBase64 . fileContent) o, fileEncode = False }

instance ToJSON ProxmoxFileWriteRequest where
  toJSON (ProxmoxFileWriteRequest { .. }) = object
    [ "content" .= fileContent
    , "file" .= filePath
    , "encode" .= if fileEncode then String "1" else String "0"
    ]

instance FromJSON ProxmoxFileWriteRequest where
  parseJSON = withObject "ProxmoxFileWriteRequest" $ \v -> ProxmoxFileWriteRequest
    <$> v .: "content"
    <*> v .: "file"
    <*> v .:? "encode" .!= True

data ProxmoxAgentInfo = ProxmoxAgentInfo
  { agentVersion      :: !String
  , supportedCommands :: ![ProxmoxAgentCommand]
  } deriving (Show, Eq, Ord)

instance FromJSON ProxmoxAgentInfo where
  parseJSON = withObject "ProxmoxAgentInfo" $ \v -> ProxmoxAgentInfo
    <$> v .:? "version" .!= ""
    <*> v .:? "supported_commands" .!= []

instance ToJSON ProxmoxAgentInfo where
  toJSON (ProxmoxAgentInfo { .. }) = object
    [ "version" .= agentVersion
    , "supported_commands" .= supportedCommands
    ]

data ProxmoxAgentCommand = ProxmoxAgentCommand
  { agentCommandName            :: !String
  , agentCommandEnabled         :: !Bool
  , agentCommandSuccessResponse :: !Bool
  } deriving (Show, Eq, Ord)

instance FromJSON ProxmoxAgentCommand where
  parseJSON = withObject "ProxmoxAgentCommand" $ \v -> ProxmoxAgentCommand
    <$> v .: "name"
    <*> v .:? "enabled" .!= False
    <*> v .:? "success-response" .!= False

instance ToJSON ProxmoxAgentCommand where
  toJSON (ProxmoxAgentCommand { .. }) = object
    [ "name" .= agentCommandName
    , "enabled" .= agentCommandEnabled
    , "success-response" .= agentCommandSuccessResponse
    ]

data ProxmoxExecRequest = ProxmoxExecRequest
  { execCommand   :: ![String]
  , execInputData :: !(Maybe String)
  } deriving (Show, Eq, Ord)

instance FromJSON ProxmoxExecRequest where
  parseJSON = withObject "ProxmoxExecRequest" $ \v -> ProxmoxExecRequest
    <$> v .: "command"
    <*> v .:? "input-data"

instance ToJSON ProxmoxExecRequest where
  toJSON (ProxmoxExecRequest { .. }) = object
    [ "command" .= execCommand
    , "input-data" .= execInputData
    ]

newtype ProxmoxPIDWrapper = ProxmoxPIDWrapper Int deriving (Show, Eq, Ord)

instance FromJSON ProxmoxPIDWrapper where
  parseJSON = withObject "ProxmoxPID" $ \v -> ProxmoxPIDWrapper <$> v .:? "pid" .!= (-1)

instance ToJSON ProxmoxPIDWrapper where
  toJSON (ProxmoxPIDWrapper pid) = object [ "pid" .= pid ]

data ProxmoxExecResponse = ProxmoxExecResponse
  { execExited        :: !Bool
  , execStderr        :: !(Maybe String)
  , execStderrCropped :: !Bool
  , execExitcode      :: !(Maybe Int)
  , execStdout        :: !(Maybe String)
  , execStdoutCropped :: !Bool
  , execSignal        :: !(Maybe Int)
  } deriving (Show, Eq, Ord)

instance ToJSON ProxmoxExecResponse where
  toJSON (ProxmoxExecResponse { .. }) = object
    [ "exited" .= execExited
    , "err-data" .= execStderr
    , "err-truncated" .= execStderrCropped
    , "exitcode" .= execExitcode
    , "out-data" .= execStdout
    , "out-truncated" .= execStdoutCropped
    , "signal" .= execSignal
    ]

instance FromJSON ProxmoxExecResponse where
  parseJSON = withObject "ProxmoxExecResponse" $ \v -> ProxmoxExecResponse
    <$> nullDefaultWrapper (KM.lookup "exited" v) False variableBooleanParser
    <*> nullDefaultWrapper (KM.lookup "err-data" v) Nothing stringParser
    <*> nullDefaultWrapper (KM.lookup "err-truncated" v) False variableBooleanParser
    <*> nullMaybeWrapper (KM.lookup "exitcode" v) intStringParser
    <*> nullDefaultWrapper (KM.lookup "out-data" v) Nothing stringParser
    <*> nullDefaultWrapper (KM.lookup "out-truncated" v) False variableBooleanParser
    <*> nullMaybeWrapper (KM.lookup "signal" v) intStringParser
