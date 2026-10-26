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
{-# LANGUAGE FlexibleInstances          #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE MultiParamTypeClasses      #-}
{-# LANGUAGE OverloadedStrings          #-}
module Proxmox.Deploy.Models.Transaction
  ( TransactionStage(..)
  , TransactionAction(..)
  , TransactionException(..)
  , TransactionState(..)
  , StatefulTransactionT(..)
  , DeployTarget(..)
  , defaultClientErrorWrapper
  , defaultTransactionDelayAfter
  , TransactionCommand(..)
  , defaultInMemoryState
  , isVMConfigAction
  , isAfterVMConfigAction
  ) where

import           Control.Concurrent.STM
import           Control.Monad.Catch
import           Control.Monad.Except
import           Control.Monad.IO.Class
import           Control.Monad.Logger
import           Control.Monad.Reader
import           Control.Monad.State                   (MonadState, get, gets)
import           Control.Monad.Trans.Except
import           Control.Monad.Trans.State             (StateT)
import           Data.Aeson
import qualified Data.Map                              as M
import           Data.Text                             (Text)
import qualified Data.Text                             as T
import           Proxmox.Deploy.Models.Config
import           Proxmox.Deploy.Models.Config.Network
import           Proxmox.Deploy.Models.Config.Template
import           Proxmox.Deploy.Models.Config.VM
import           Proxmox.Deploy.Types
import           Proxmox.Models.Agent
import           Proxmox.Models.Network
import           Proxmox.Models.SDNNetwork
import           Proxmox.Models.Snapshot
import           Proxmox.Models.VMClone
import           Proxmox.Schema
import           Servant.Client

data TransactionCommand = TransactionCommand
  { commandId    :: !(Maybe String)
  , commandArgs  :: ![String]
  , commandStdin :: !String
  } deriving (Show, Eq)

data TransactionStage
  = NetworkExists ConfigNetwork
  | NetworkNotExists ConfigNetwork
  | VMExists ConfigVM
  | VMNotExists ConfigVM
  | TemplateExists ConfigTemplate
  | NetworkConnected String ConfigVMNetwork
  | NetworksRemoved String
  | VMStopped ConfigVM
  | VMRunning ConfigVM
  | SnapshotExists ConfigVM ProxmoxSnapshotCreate
  | SnapshotNotExists ConfigVM ProxmoxSnapshotCreate
  | VMRollbacked ConfigVM String
  | CommandExecuted String TransactionCommand
  | FileExists String ProxmoxFileWriteRequest
  deriving (Show, Eq)

data TransactionAction
  = DeploySDNNetwork ProxmoxSDNNetworkCreate
  | DestroySDNNetwork ProxmoxSDNNetworkCreate
  | UnassignVMID String
  | AssignVMID String
  | CloneVM ProxmoxVMCloneParams
  | ConfigureVM String ConfigVM
  | ConfigureVMRaw String (M.Map String Value)
  | SetVMDisplay String Int
  | CreateVM ConfigVM -- replace
  | DestroyVM String
  | StopVM String
  | StartVM String
  | RemoveNetworks String
  | AttachNetwork String ConfigVMNetwork
  | TransactionDelayAfter Int TransactionAction
  | DetachNetwork String Int
  | MakeSnapshot String ProxmoxSnapshotCreate
  | DeleteSnapshot String ProxmoxSnapshotCreate
  | RollbackVM String String
  | ApplySDNNetworks
  | AllocateDisk String ConfigVMDisk
  | CreateBridge ProxmoxNetworkCreate
  | DestroyBridge ProxmoxNetworkCreate
  | UpdateNodeNetworks
  | ExecuteCommand String TransactionCommand
  | WriteFile String ProxmoxFileWriteRequest
  | AfterVMConfig String TransactionAction
  deriving (Show, Eq)

isAfterVMConfigAction :: TransactionAction -> Bool
isAfterVMConfigAction (AfterVMConfig {}) = True
isAfterVMConfigAction _                  = False

-- function that returns True is action changes PVE config of VM
isVMConfigAction :: String -> TransactionAction -> Bool
isVMConfigAction vmName (CloneVM ProxmoxVMCloneParams {proxmoxVMCloneName=cloneName}) = Just (T.pack vmName) == cloneName
isVMConfigAction vmName (ConfigureVM targetName _) = vmName == targetName
isVMConfigAction vmName (ConfigureVMRaw targetName _) = vmName == targetName
isVMConfigAction vmName (SetVMDisplay targetName _) = vmName == targetName
isVMConfigAction vmName (RemoveNetworks targetName) = vmName == targetName
isVMConfigAction vmName (AttachNetwork targetName _) = vmName == targetName
isVMConfigAction vmName (TransactionDelayAfter _ action) = isVMConfigAction vmName action
isVMConfigAction vmName (DetachNetwork targetName _) = vmName == targetName
isVMConfigAction vmName (AllocateDisk targetName _) = vmName == targetName
isVMConfigAction _ (AfterVMConfig _ _) = False -- meaning of stage is skipping config, not store it or sort it around
isVMConfigAction _ (DeploySDNNetwork _) = False
isVMConfigAction _ (DestroySDNNetwork _) = False
isVMConfigAction _ (UnassignVMID _) = False
isVMConfigAction _ (AssignVMID _) = False
isVMConfigAction _ (CreateVM _) = False
isVMConfigAction _ (DestroyVM _) = False
isVMConfigAction _ (StopVM _) = False
isVMConfigAction _ (StartVM _) = False
isVMConfigAction _ (MakeSnapshot _ _) = False
isVMConfigAction _ (DeleteSnapshot _ _) = False
isVMConfigAction _ (RollbackVM _ _) = False
isVMConfigAction _ ApplySDNNetworks = False
isVMConfigAction _ (CreateBridge _) = False
isVMConfigAction _ (DestroyBridge _) = False
isVMConfigAction _ UpdateNodeNetworks = False
isVMConfigAction _ (ExecuteCommand _ _) = False
isVMConfigAction _ (WriteFile _ _) = False

data DeployTarget = Deploy | Destroy deriving (Show, Eq)

data TransactionException = BridgeNotFound String
  | SDNZoneNotFound String
  | SDNVnetNotFound String
  | SDNVnetDeleteError String
  | TemplateNotFound ConfigTemplate
  | TemplateNodeNotFound ConfigTemplate
  | NonTemplateLink ConfigTemplate
  | FileError String
  | ClientError ClientError
  | MachineHasNoID String
  | VMDeleteError Int
  | VMLocked Int
  | UnknownError String
  | VMIDTaken Int
  | NetworkIsNotDeclared String
  | VMConfigIsNotFound String
  | StorageNotFound String
  | ConfigurationError String
  | AllocationFailed String ConfigVMDisk deriving Show

defaultTransactionDelayAfter :: TransactionAction -> TransactionAction
defaultTransactionDelayAfter = TransactionDelayAfter 5

data TransactionState = TransactionState
  { transactionAllocateVMIDF :: StatefulTransactionT Int
  , transactionDataGetF      :: StatefulTransactionT TransactionData
  , transactionDataSetF      :: TransactionData -> StatefulTransactionT ()
  , transactionActions       :: ![TransactionAction]
  , transactionDeployConfig  :: !DeployConfig
  , transactionProxmoxState  :: !ProxmoxState
  , transactionTarget        :: !DeployTarget
  , transactionLogFunction :: !(Loc -> LogSource -> LogLevel -> LogStr -> IO ())
  }

defaultInMemoryState :: (MonadIO m) => DeployTarget -> ProxmoxState -> (Loc -> LogSource -> LogLevel -> LogStr -> IO ()) -> DeployConfig -> m TransactionState
defaultInMemoryState target state logF deployConfig = do
  dataVar <- liftIO $ newTVarIO (TransactionData M.empty M.empty)
  pure $ TransactionState { transactionTarget=target
        , transactionProxmoxState=state
        , transactionLogFunction=logF
        , transactionDeployConfig=deployConfig
        , transactionDataSetF=(\s -> (liftIO . atomically) $ writeTVar dataVar s)
        , transactionDataGetF=liftIO $ readTVarIO dataVar
        , transactionAllocateVMIDF=throwError (UnknownError "Cant allocate VMID")
        , transactionActions=[]
        }

newtype StatefulTransactionT a = StatefulTransactionT { unTransaction :: StateT TransactionState (ExceptT TransactionException IO) a }
  deriving (Functor, Applicative, Monad, MonadIO, MonadState TransactionState, MonadError TransactionException)

instance MonadThrow StatefulTransactionT where
  throwM = (throwError . UnknownError . show)

instance MonadLogger StatefulTransactionT where
  monadLoggerLog loc src level msg = do
    f <- gets transactionLogFunction
    liftIO $ f loc src level (toLogStr msg)

instance MonadLoggerIO StatefulTransactionT where
  askLoggerIO = gets transactionLogFunction

defaultClientErrorWrapper :: Either ClientError a -> StatefulTransactionT a
defaultClientErrorWrapper (Left e)  = throwError (ClientError e)
defaultClientErrorWrapper (Right v) = pure v
