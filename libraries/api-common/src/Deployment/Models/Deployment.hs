{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards   #-}
module Deployment.Models.Deployment
  ( DeploymentCreate(..)
  , DeploymentTemplate(..)
  , DeploymentInstance(..)
  , DeploymentInstanceBrief(..)
  , PowerState(..)
  , DeploymentStatus(..)
  , DeploymentPatch(..)
  , DeploymentSnapshotPolicy(..)
  , DeploymentCriterion(..)
  , DeploymentCriterionResult(..)
  , DeploymentTemplatePatch(..)
  , DeploymentCheckPolicy(..)
  , DeploymentLogRequest(..)
  ) where

import           Control.Applicative
import           Data.Aeson
import qualified Data.Aeson.KeyMap                    as KM
import qualified Data.Map                             as M
import           Data.Text
import           Proxmox.Deploy.Models.Config
import           Proxmox.Deploy.Models.Config.Network
import           Proxmox.Deploy.Models.Config.VM
import           Proxmox.Models.Agent
import           Proxmox.Utils.Parsers

data DeploymentLogRequest = DeploymentLogRequest { logReqMessage :: !Text, logReqTS :: !Int } deriving (Show, Eq)

instance ToJSON DeploymentLogRequest where
  toJSON (DeploymentLogRequest msg ts) = object [ "ts" .= ts, "message" .= msg ]

instance FromJSON DeploymentLogRequest where
  parseJSON = withObject "DeploymentLogRequest" $ \v -> DeploymentLogRequest
    <$> v .: "message"
    <*> v .: "ts"

data DeploymentCriterionResult = DeploymentCriterionResult
  { deploymentCriterionResult     :: !ProxmoxExecResponse
  , deploymentCriterionResultName :: !Text
  } deriving (Show, Eq, Ord)

instance ToJSON DeploymentCriterionResult where
  toJSON (DeploymentCriterionResult { .. }) = object
    [ "name" .= deploymentCriterionResultName
    , "result" .= deploymentCriterionResult
    ]

instance FromJSON DeploymentCriterionResult where
  parseJSON = withObject "DeploymentCriterionResult" $ \v -> DeploymentCriterionResult
    <$> v .: "result"
    <*> v .: "name"

data DeploymentCriterion = DeploymentCriterion
  { deploymentCriterionName    :: !Text
  , deploymentCriterionScript  :: !Text
  , deploymentCriterionRunPath :: !Text
  , deploymentCriterionRunOn   :: !Text
  } deriving (Show, Eq, Ord)

instance ToJSON DeploymentCriterion where
  toJSON (DeploymentCriterion { .. }) = object
    [ "name" .= deploymentCriterionName
    , "script" .= deploymentCriterionScript
    , "shell" .= deploymentCriterionRunPath
    , "runOn" .= deploymentCriterionRunOn
    ]

emptyStringParser Nothing def            = pure def
emptyStringParser (Just (String "")) def = pure def
emptyStringParser (Just (String nonEmptyValue)) _ = pure nonEmptyValue
emptyStringParser (Just Null) def        = pure def
emptyStringParser (Just (Array _)) _ = error "Error: got array, awaited string"
emptyStringParser (Just (Object _)) _ = error "Error: got object, awaited string"
emptyStringParser (Just (Number _)) _ = error "Error: got number, awaited string"
emptyStringParser (Just (Bool _)) _ = error "Error: got bool, awaited string"

instance FromJSON DeploymentCriterion where
  parseJSON = withObject "DeploymentCriterion" $ \v -> DeploymentCriterion
    <$> v .: "name"
    <*> v .: "script"
    <*> emptyStringParser (KM.lookup "shell" v) "bash"
    <*> v .: "runOn"

newtype PowerState = PowerState Bool deriving (Show, Eq)

instance ToJSON PowerState where
  toJSON (PowerState v) = object ["power" .= v]

instance FromJSON PowerState where
  parseJSON = withObject "PowerState" $ \v -> PowerState <$> v .: "power"

data DeploymentCheckPolicy = DeploymentCheckPolicy
  { deploymentCheckActivityWindow :: !Int
  , deploymentCheckDelay          :: !Int
  , deploymentCheckShareResults   :: !Bool
  } deriving (Show, Eq, Ord)

instance ToJSON DeploymentCheckPolicy where
  toJSON (DeploymentCheckPolicy { .. }) = object
    [ "activityWindow" .= deploymentCheckActivityWindow
    , "checkDelay" .= deploymentCheckDelay
    , "shareCheckResults" .= deploymentCheckShareResults
    ]

instance FromJSON DeploymentCheckPolicy where
  parseJSON = withObject "DeploymentCheckPolicy" $ \v -> DeploymentCheckPolicy
    <$> v .:? "activityWindow" .!= 0
    <*> v .:? "checkDelay" .!= 0
    <*> v .:? "shareCheckResults" .!= False

data DeploymentSnapshotPolicy = DeploymentSnapshotPolicy
  { deploymentSnapshotQuota       :: !Int
  , deploymentSnapshotDeleteOwned :: !Bool
  , deploymentSnapshotUseAny      :: !Bool
  , deploymentSnapshotDeleteAny   :: !Bool
  } deriving (Show, Eq, Ord)

instance ToJSON DeploymentSnapshotPolicy where
  toJSON (DeploymentSnapshotPolicy { .. }) = object
    [ "quota" .= deploymentSnapshotQuota
    , "deleteOwned" .= deploymentSnapshotDeleteOwned
    , "useAny" .= deploymentSnapshotUseAny
    , "deleteAny" .= deploymentSnapshotDeleteAny
    ]

instance FromJSON DeploymentSnapshotPolicy where
  parseJSON = withObject "DeploymentSnapshotPolicy" $ \v -> DeploymentSnapshotPolicy
    <$> v .:? "quota" .!= 0
    <*> v .:? "deleteOwned" .!= True
    <*> v .: "useAny"
    <*> v .: "deleteAny"

data DeploymentTemplatePatch = DeploymentTemplatePatch
  { patchTemplateTitle          :: !(Maybe Text)
  , patchTemplateVMs            :: !(Maybe [ConfigVM])
  , patchTemplateAvailableVMs   :: !(Maybe [Text])
  , patchTemplateNetworks       :: !(Maybe [ConfigNetwork])
  , patchTemplateSnapshotPolicy :: !(Maybe DeploymentSnapshotPolicy)
  , patchTemplateCriterions     :: !(Maybe [DeploymentCriterion])
  , patchTemplateCheckPolicy    :: !(Maybe DeploymentCheckPolicy)
  } deriving (Show, Eq, Ord)

instance FromJSON DeploymentTemplatePatch where
  parseJSON = withObject "DeploymentTemplatePatch" $ \v -> DeploymentTemplatePatch
    <$> v .:? "title"
    <*> v .:? "vms"
    <*> v .:? "availableVMs"
    <*> v .:? "networks"
    <*> v .:? "snapshot"
    <*> v .:? "criterions"
    <*> v .:? "checkPolicy"

instance ToJSON DeploymentTemplatePatch where
  toJSON (DeploymentTemplatePatch { .. }) = object
    [ "title" .= patchTemplateTitle
    , "vms" .= patchTemplateVMs
    , "availableVMs" .= patchTemplateAvailableVMs
    , "networks" .= patchTemplateNetworks
    , "snapshot" .= patchTemplateSnapshotPolicy
    , "criterions" .= patchTemplateCriterions
    , "checkPolicy" .= patchTemplateCheckPolicy
    ]

data DeploymentCreate = DeploymentCreate
  { reqTitle          :: !Text
  , reqVMs            :: ![ConfigVM]
  , reqAvailableVMs   :: ![Text]
  , reqNetworks       :: ![ConfigNetwork]
  , reqSnapshotPolicy :: !DeploymentSnapshotPolicy
  , reqCriterions     :: ![DeploymentCriterion]
  , reqCheckPolicy    :: !DeploymentCheckPolicy
  } deriving (Show, Eq)

instance ToJSON DeploymentCreate where
  toJSON (DeploymentCreate { .. }) = object
    [ "title" .= reqTitle
    , "vms" .= reqVMs
    , "availableVMs" .= reqAvailableVMs
    , "networks" .= reqNetworks
    , "snapshot" .= reqSnapshotPolicy
    , "criterions" .= reqCriterions
    , "checkPolicy" .= reqCheckPolicy
    ]

instance FromJSON DeploymentCreate where
  parseJSON = withObject "DeploymentCreate" $ \v -> DeploymentCreate
    <$> v .: "title"
    <*> v .: "vms"
    <*> v .: "availableVMs"
    <*> (v .: "existingNetworks" <|> v .: "networks")
    <*> v .: "snapshot"
    <*> v .:? "criterions" .!= []
    <*> v .: "checkPolicy"

data DeploymentTemplate = DeploymentTemplate
  { templateId             :: !Int
  , templateOwner          :: !Text
  , templateTitle          :: !Text
  , templateVMs            :: ![ConfigVM]
  , templateAvaiableVMs    :: ![Text]
  , templateNetworks       :: ![ConfigNetwork]
  , templateHiddenFor      :: ![Text]
  , templateSnapshotPolicy :: !DeploymentSnapshotPolicy
  , templateCriterions     :: ![DeploymentCriterion]
  , templateCheckPolicy    :: !DeploymentCheckPolicy  } deriving (Show, Eq, Ord)

instance FromJSON DeploymentTemplate where
  parseJSON = withObject "DeploymentTemplate" $ \v -> DeploymentTemplate
    <$> v .: "id"
    <*> v .: "owner"
    <*> v .: "title"
    <*> v .: "vms"
    <*> v .: "availableVMs"
    <*> (v .: "existingNetworks" <|> v .: "networks")
    <*> v .: "hiddenFor"
    <*> v .: "snapshot"
    <*> v .:? "criterions" .!= []
    <*> v .: "checkPolicy"

instance ToJSON DeploymentTemplate where
  toJSON (DeploymentTemplate { .. }) = object
    [ "id" .= templateId
    , "owner" .= templateOwner
    , "title" .= templateTitle
    , "vms" .= templateVMs
    , "availableVMs" .= templateAvaiableVMs
    , "networks" .= templateNetworks
    , "hiddenFor" .= templateHiddenFor
    , "snapshot" .= templateSnapshotPolicy
    , "criterions" .= templateCriterions
    , "checkPolicy" .= templateCheckPolicy
    ]

data DeploymentStatus = Created | Deploying | Deployed | Destroying | Failed deriving (Show, Eq)

instance ToJSON DeploymentStatus where
  toJSON Deploying  = "deploying"
  toJSON Deployed   = "deployed"
  toJSON Destroying = "destroying"
  toJSON Created    = "created"
  toJSON Failed     = "failed"

instance FromJSON DeploymentStatus where
  parseJSON (String "deploying")  = pure Deploying
  parseJSON (String "deployed")   = pure Deployed
  parseJSON (String "destroying") = pure Destroying
  parseJSON (String "created")    = pure Created
  parseJSON (String "failed")     = pure Failed
  parseJSON _                     = fail "Invalid deployment status value"

data DeploymentInstanceBrief = DeploymentInstanceBrief
  { briefDeploymentTitle  :: !Text
  , briefDeploymentId     :: !Text
  , briefDeploymentStatus :: !DeploymentStatus
  , briefDeploymentUser   :: !Text
  } deriving (Show, Eq)

instance ToJSON DeploymentInstanceBrief where
  toJSON (DeploymentInstanceBrief { .. }) = object
    [ "id" .= briefDeploymentId
    , "title" .= briefDeploymentTitle
    , "status" .= briefDeploymentStatus
    , "userId" .= briefDeploymentUser
    ]

instance FromJSON DeploymentInstanceBrief where
  parseJSON = withObject "DeploymentInstanceBrief" $ \v -> DeploymentInstanceBrief
    <$> v .: "title"
    <*> v .: "id"
    <*> v .: "status"
    <*> v .: "userId"

data DeploymentPatch = DeploymentPatch
  { patchInstanceDeployConfig :: !(Maybe DeployConfig)
  , patchInstanceNetworkMap   :: !(Maybe (M.Map String String))
  , patchInstanceState        :: !(Maybe DeploymentStatus)
  , patchInstanceVMLinks      :: !(Maybe (M.Map String String))
  , patchInstanceCriterions   :: !(Maybe [DeploymentCriterionResult])
  } deriving (Show, Eq)

instance ToJSON DeploymentPatch where
  toJSON (DeploymentPatch { .. }) = object
    [ "deployConfig" .= patchInstanceDeployConfig
    , "networkMap" .= patchInstanceNetworkMap
    , "vmLinks" .= patchInstanceVMLinks
    , "state" .= patchInstanceState
    , "results" .= patchInstanceCriterions
    ]

instance FromJSON DeploymentPatch where
  parseJSON = withObject "DeploymentPatch" $ \v -> DeploymentPatch
    <$> v .:? "deployConfig"
    <*> v .:? "networkMap"
    <*> v .:? "state"
    <*> v .:? "vmLinks"
    <*> v .:? "results"

data DeploymentInstance = DeploymentInstance
  { instanceTitle         :: !Text
  , instanceOf            :: !Int
  , instanceDeployConfig  :: !(Maybe DeployConfig)
  , instanceNetworkMap    :: !(Maybe (M.Map String String))
  , instanceLogs          :: ![Text]
  , instanceVMLinks       :: !(M.Map Text Text)
  , instanceVMPower       :: !(M.Map Text Bool)
  , instanceState         :: !DeploymentStatus
  , instanceUser          :: !Text
  , instanceCriterions    :: ![DeploymentCriterionResult]
  , instanceLastCheckTime :: !Int
  } deriving (Show)

instance ToJSON DeploymentInstance where
  toJSON (DeploymentInstance { .. }) = object
    [ "title" .= instanceTitle
    , "parentTemplateId" .= instanceOf
    , "deployConfig" .= instanceDeployConfig
    , "networkMap" .= instanceNetworkMap
    , "logs" .= instanceLogs
    , "vmLinks" .= instanceVMLinks
    , "state" .= instanceState
    , "userId" .= instanceUser
    , "vmPower" .= instanceVMPower
    , "results" .= instanceCriterions
    , "lastCheckTime" .= instanceLastCheckTime
    ]

instance FromJSON DeploymentInstance where
  parseJSON = withObject "DeploymentInstance" $ \v -> DeploymentInstance
    <$> v .: "title"
    <*> v .: "parentTemplateId"
    <*> v .:? "deployConfig"
    <*> v .:? "networkMap"
    <*> v .:? "logs" .!= []
    <*> v .:? "vmLinks" .!= M.empty
    <*> v .:? "vmPower" .!= M.empty
    <*> v .: "state"
    <*> v .: "userId"
    <*> v .:? "results" .!= []
    <*> v .:? "lastCheckTime" .!= 0
