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
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards   #-}
{-# LANGUAGE TemplateHaskell   #-}
module Handler.Snapshot
  ( jobserviceSnapshot
  , jobserviceRollback
  ) where

import           Api.Keycloak.Models
import           Api.Keycloak.Token
import           Api.Retry
import           Control.Exception (throwIO)
import           Config
import           Control.Monad.Logger
import           Control.Monad.Reader
import           Data.Maybe                        (isNothing)
import           Data.Text                         (Text)
import qualified Data.Text                         as T
import qualified Deployment.Client                 as D
import           Deployment.Models.Deployment
import           Handler.Utils
import           Jobservice.Models
import           Proxmox.Deploy.Models.Config
import           Proxmox.Deploy.Models.Config.VM
import           Proxmox.Deploy.Models.Transaction
import           Proxmox.Models.Snapshot
import           Service.Environment

defaultErrorFallback :: JobserviceMessageMeta -> String -> AppT (Maybe a)
defaultErrorFallback m@(JobserviceMessageMeta { .. }) err = do
  $(logError) $ "[" <> deploymentId <> "]" <> T.pack err
  liftIO $ throwIO $ userError err

jobserviceRollback :: JobserviceMessageMeta -> Text -> Text -> AppT ()
jobserviceRollback m@(JobserviceMessageMeta { .. }) snapName mask = do
  $(logInfo) $ "Rollback of instance " <> (T.pack . show) deploymentId
  deploymentEnv <- asks $ getEnvFor DeploymentService
  instance'' <- withTokenVariable $ \t -> do
    defaultRetryClient deploymentEnv $ D.getDeploymentInstance deploymentId (BearerWrapper t)
  instance' <- unpackError instance'' (defaultErrorFallback m)
  case instance' of
    Nothing -> pure ()
    (Just (DeploymentInstance { .. })) -> do
      case instanceDeployConfig of
        Nothing -> do
          $(logError) $ "Deployment config is not set!"
          -- logInstance "Deployment config is not set!"
          liftIO $ throwIO $ userError "Deployment config is not set"
        (Just deployConfig@(DeployConfig { deployVMs = vms })) -> do
          let vmNames = map (T.pack . configVMName) vms
          let filterF = createMaskFunction vmNames mask
          success <- deployTransaction (map (`VMRollbacked` T.unpack snapName) (filter filterF vms)) deploymentId deployConfig
          when (isNothing success) $ liftIO $ throwIO $ userError "Snapshot/rollback transaction failed"

jobserviceSnapshot :: JobserviceMessageMeta -> Text -> Bool -> Text -> Text -> AppT ()
jobserviceSnapshot m@(JobserviceMessageMeta { .. }) snapName delete mask comment = do
  $(logInfo) $ "Snapping instance " <> (T.pack . show) deploymentId
  deploymentEnv <- asks $ getEnvFor DeploymentService
  instance'' <- withTokenVariable $ \t -> do
    defaultRetryClient deploymentEnv $ D.getDeploymentInstance deploymentId (BearerWrapper t)
  instance' <- unpackError instance'' (defaultErrorFallback m)
  case instance' of
    Nothing -> pure ()
    (Just (DeploymentInstance { .. })) -> do
      case instanceDeployConfig of
        Nothing -> do
          $(logError) $ "Deployment config is not set!"
          liftIO $ throwIO $ userError "Deployment config is not set"
        (Just deployConfig@(DeployConfig { deployVMs = vms })) -> do
          let vmNames = map (T.pack . configVMName) vms
          let filterF = createMaskFunction vmNames mask
          -- TODO: statefullness control
          success <- deployTransaction (map ((\x -> if delete then flip SnapshotNotExists x else flip SnapshotExists x) (ProxmoxSnapshotCreate {snapshotCreateStateful=Just False, snapshotCreateName=snapName, snapshotCreateDesc=Just comment})) (filter filterF vms)) deploymentId deployConfig
          when (isNothing success) $ liftIO $ throwIO $ userError "Snapshot/rollback transaction failed"
