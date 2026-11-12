{-# LANGUAGE DataKinds         #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards   #-}
{-# LANGUAGE TypeOperators     #-}
module Deployment.Schema
  ( DeploymentAPI
  ) where

import           Api
import           Data.Aeson
import qualified Data.Map                              as M
import           Data.Text
import           Deployment.Models.Connection
import           Deployment.Models.Deployment
import           Deployment.Models.Stats
import           Deployment.Models.Template
import           Proxmox.Deploy.Models.Config.Template
import           Proxmox.Models.Snapshot
import           Servant.API

type DeploymentTemplateCapture = Capture "DeploymentTemplateID" Int
type NodeNameCapture = Capture "NodeName" Text
type DeploymentInstanceCapture = Capture "DeploymentInstanceID" Text

type DeploymentAPI = "api" :> "deployment" :> "templates" :> QueryParam "page" Int :> AuthHeader :> Get '[JSON] (PagedResponse [ConfigTemplate])
  :<|> "api" :> "deployment" :> "templates" :> Capture "templateID" Int :> AuthHeader :> Delete '[JSON] ()
  :<|> "api" :> "deployment" :> "templates" :> Capture "templateID" Int :> ReqBody '[JSON] DeploymentImagePatch :> AuthHeader :> Patch '[JSON] ()
  :<|> "api" :> "deployment" :> "templates" :> Capture "templateID" Int :> AuthHeader :> Get '[JSON] ConfigTemplate
  :<|> "api" :> "deployment" :> "templates" :> ReqBody '[JSON] ConfigTemplate :> AuthHeader :> Post '[JSON] ()
  :<|> "api" :> "deployment" :> "deployments" :> QueryParam "page" Int :> QueryParam "q" Text :> AuthHeader :> Get '[JSON] (PagedResponse [DeploymentTemplate])
  :<|> "api" :> "deployment" :> "deployments" :> ReqBody '[JSON] DeploymentCreate :> AuthHeader :> Post '[JSON] ()
  :<|> "api" :> "deployment" :> "deployments" :> DeploymentTemplateCapture :> AuthHeader :> Get '[JSON] DeploymentTemplate
  :<|> "api" :> "deployment" :> "deployments" :> DeploymentTemplateCapture :> AuthHeader :> Delete '[JSON] ()
  :<|> "api" :> "deployment" :> "deployments" :> DeploymentTemplateCapture :> ReqBody '[JSON] DeploymentTemplatePatch :> AuthHeader :> Patch '[JSON] ()
  :<|> "api" :> "deployment" :> "deployments" :> DeploymentTemplateCapture :> "deploy" :> "group" :> QueryParam "group" Text :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "deployments" :> DeploymentTemplateCapture :> "destroy" :> "group" :> QueryParam "group" Text :> QueryParam "force" Int :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "deployments" :> DeploymentTemplateCapture :> "snapshot" :> "group" :> QueryParam "group" Text :> QueryParam "snapname" Text :> QueryParam "mask" Text :> QueryFlag "delete" :> QueryFlag "rollback" :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "deployments" :> DeploymentTemplateCapture :> "power" :> "group" :> QueryParam "group" Text :> QueryParam "mask" Text :> QueryFlag "on" :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "vmid" :> NodeNameCapture :> DeploymentInstanceCapture :> QueryParam "amount" Int :> AuthHeader :> Get '[JSON] [Int]
  :<|> "api" :> "deployment" :> "display" :> NodeNameCapture :> DeploymentInstanceCapture :> QueryParam "amount" Int :> AuthHeader :> Get '[JSON] [Int]
  :<|> "api" :> "deployment" :> "deployments" :> DeploymentTemplateCapture :> "instances" :> QueryParam "page" Int :> QueryParam "group" Text :> QueryParam "q" Text :> AuthHeader :> Get '[JSON] (PagedResponse [DeploymentInstanceBrief])
  :<|> "api" :> "deployment" :> "instances" :> "my" :> QueryParam "page" Int :> AuthHeader :> Get '[JSON] (PagedResponse [DeploymentInstanceBrief])
  :<|> "api" :> "deployment" :> "instances" :> DeploymentInstanceCapture :> AuthHeader :> Get '[JSON] DeploymentInstance
  :<|> "api" :> "deployment" :> "instances" :> DeploymentInstanceCapture :> "power" :> QueryFlag "on" :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "vm" :> Capture "VmPort" Text :> "power" :> AuthHeader :> Get '[JSON] PowerState
  :<|> "api" :> "deployment" :> "vm" :> Capture "VmPort" Text :> "power" :> "switch" :> AuthHeader :> Get '[JSON] PowerState
  :<|> "api" :> "deployment" :> "vm" :> Capture "VmPort" Text :> "networks" :> AuthHeader :> Get '[JSON] (M.Map String String)
  :<|> "api" :> "deployment" :> "vmport" :> "access" :> Header' '[Required] "X-VM-PORT" Text :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "deployments" :> DeploymentTemplateCapture :> "instances" :> "stats" :> QueryParam "group" Text :> QueryParam "q" Text :> AuthHeader :> Get '[JSON] DeploymentStats
  :<|> "api" :> "deployment" :> "instances" :> DeploymentInstanceCapture :> "destroy" :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "instances" :> DeploymentInstanceCapture :> "snapshot" :> QueryParam "snapname" Text :> QueryParam "mask" Text :> QueryFlag "delete" :> QueryFlag "rollback" :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "network" :> NodeNameCapture :> Capture "DeploymentInstanceID" Text :> QueryParam "amount" Int :> AuthHeader :> Get '[JSON] [String]
  :<|> "api" :> "deployment" :> "instances" :> Capture "DeploymentInstanceID" Text :> ReqBody '[JSON] DeploymentPatch :> AuthHeader :> Patch '[JSON] ()
  :<|> "api" :> "deployment" :> "templates" :> "names" :> "list" :> ReqBody '[JSON] [Text] :> AuthHeader :> Post '[JSON] [ConfigTemplate]
  :<|> "api" :> "deployment" :> "instances" :> DeploymentInstanceCapture :> AuthHeader :> Delete '[JSON] ()
  :<|> "api" :> "deployment" :> "vm" :> "allocations" :> "amount" :> "undeployed" :> AuthHeader :> Get '[JSON] (M.Map Text Int)
  :<|> "api" :> "deployment" :> "instances" :> DeploymentInstanceCapture :> "log" :> ReqBody '[JSON] DeploymentLogRequest :> AuthHeader :> Post '[JSON] ()
  :<|> "api" :> "deployment" :> "deployments" :> DeploymentTemplateCapture :> "hide" :> QueryParam "group" Text :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "vm" :> Capture "VmPort" Text :> "snapshot" :> "policy" :> AuthHeader :> Get '[JSON] DeploymentSnapshotPolicy
  :<|> "api" :> "deployment" :> "vm" :> Capture "VmPort" Text :> "snapshot" :> QueryParam "name" Text :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "vm" :> Capture "VmPort" Text :> "snapshot" :> QueryParam "name" Text :> AuthHeader :> Delete '[JSON] ()
  :<|> "api" :> "deployment" :> "vm" :> Capture "VmPort" Text :> "snapshot" :> "list" :> AuthHeader :> Get '[JSON] [ProxmoxSnapshot]
  :<|> "api" :> "deployment" :> "vm" :> Capture "VmPort" Text :> "snapshot" :> "rollback" :> QueryParam "name" Text :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "ownership" :> "deployment" :> Capture "userId" Text :> QueryParam "page" Int :> AuthHeader :> Get '[JSON] (PagedResponse [DeploymentTemplate])
  :<|> "api" :> "deployment" :> "deployments" :> DeploymentTemplateCapture :> "check" :> "group" :> QueryParam "group" Text :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "deployments" :> "results" :> QueryParam "deploymentId" Int :> QueryParam "groupId" Text :> AuthHeader :> Get '[JSON] [DeploymentExportedCriterion]
  :<|> "api" :> "deployment" :> "deployments" :> "names" :> AuthHeader :> Get '[JSON] [M.Map String Value]
  :<|> "api" :> "deployment" :> "instances" :> DeploymentInstanceCapture :> "check" :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "connections" :> Capture "ConnectionID" Int :> "credentials" :> Header' '[Required] "X-USER-TOKEN" Text :> AuthHeader :> Get '[JSON] DeploymentConnectionCredentials
  :<|> "api" :> "deployment" :> "connections" :> Capture "ConnectionID" Int :> "access" :> Header' '[Required] "X-USER-TOKEN" Text :> AuthHeader :> Get '[JSON] ()
  :<|> "api" :> "deployment" :> "connections" :> QueryParam "page" Int :> AuthHeader :> Get '[JSON] (PagedResponse [DeploymentConnection])
  :<|> "api" :> "deployment" :> "connections" :> Capture "ConnectionID" Int :> AuthHeader :> Get '[JSON] DeploymentConnection
  :<|> "api" :> "deployment" :> "connections" :> Capture "ConnectionID" Int :> AuthHeader :> Delete '[JSON] ()
  :<|> "api" :> "deployment" :> "connections" :> ReqBody '[JSON] DeploymentConnectionCreate :> AuthHeader :> Post '[JSON] ()
  :<|> "api" :> "deployment" :> "connections" :> Capture "ConnectionID" Int :> ReqBody '[JSON] DeploymentConnectionPatch :> AuthHeader :> Patch '[JSON] ()
  :<|> "api" :> "deployment" :> "connections" :> Capture "ConnectionID" Int :> "grants" :> AuthHeader :> Get '[JSON] [Text]
  :<|> "api" :> "deployment" :> "connections" :> Capture "ConnectionID" Int :> "grant" :> Capture "UserID" Text :> AuthHeader :> Get '[JSON] Value
  :<|> "api" :> "deployment" :> "connections" :> Capture "ConnectionID" Int :> "grant" :> "group" :> Capture "GroupID" Text :> AuthHeader :> Get '[JSON] Value
  :<|> "api" :> "deployment" :> "connections" :> Capture "ConnectionID" Int :> "grants" :> "group" :> AuthHeader :> Get '[JSON] [Text]
