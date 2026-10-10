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
{-# LANGUAGE DataKinds                  #-}
{-# LANGUAGE DeriveGeneric              #-}
{-# LANGUAGE DerivingStrategies         #-}
{-# LANGUAGE EmptyDataDecls             #-}
{-# LANGUAGE FlexibleContexts           #-}
{-# LANGUAGE FlexibleInstances          #-}
{-# LANGUAGE GADTs                      #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE MultiParamTypeClasses      #-}
{-# LANGUAGE OverloadedStrings          #-}
{-# LANGUAGE QuasiQuotes                #-}
{-# LANGUAGE RecordWildCards            #-}
{-# LANGUAGE StandaloneDeriving         #-}
{-# LANGUAGE TemplateHaskell            #-}
{-# LANGUAGE TypeFamilies               #-}
{-# LANGUAGE TypeOperators              #-}
{-# LANGUAGE UndecidableInstances       #-}

module Database where

import           Config
import           Control.Monad.IO.Class
import           Control.Monad.Reader
import           Data.Aeson
import           Data.Text              (Text)
import           Database.Persist.Sql
import           Database.Persist.TH
import           Jobservice.Models

share [ mkPersist sqlSettings, mkMigrate "migrateAll"] [persistLowerCase|
TaskData
  Id Text
  confictKey Text Maybe
  status Text
  timestamp Int
  author Text Maybe
  group Text Maybe
  templateId Int default=0
  task JobserviceMessage sqltype=jsonb
  metadata JobserviceMessageMeta Maybe sqltype=jsonb
  lastStatusChange Int default=0
  lastUpdate Int
  deriving Show
|]

instance PersistField JobserviceMessage where
  toPersistValue = toPersistValueJSON
  fromPersistValue = fromPersistValueJSON

instance PersistFieldSql JobserviceMessage where
  sqlType _ = SqlOther "JSONB"

instance PersistField JobserviceMessageMeta where
  toPersistValue = toPersistValueJSON
  fromPersistValue = fromPersistValueJSON

instance PersistFieldSql JobserviceMessageMeta where
  sqlType _ = SqlOther "JSONB"

doMigration :: SqlPersistT IO ()
doMigration = runMigration migrateAll

runDB :: (MonadReader Config m, MonadIO m) => SqlPersistT IO b -> m b
runDB query = do
  pool <- asks configDBPool
  liftIO $ runSqlPool query pool

-- Queued tasks have no worker heartbeat yet and must survive consumer outages.
cleanupTasks :: MonadIO m => Int -> Int -> SqlPersistT m ()
cleanupTasks timeout now = do
  updateWhere [ TaskDataStatus ==. "running", TaskDataLastUpdate <=. now - timeout ]
    [ TaskDataStatus =. "cancelled", TaskDataLastStatusChange =. now, TaskDataLastUpdate =. now ]
  deleteWhere [ TaskDataStatus <-. ["completed", "failed", "cancelled"], TaskDataLastUpdate <=. now - 600 ]

-- A concurrent cancellation or finalization must never be overwritten by a late worker.
setTaskStatusDB :: MonadIO m => Int -> Text -> Text -> SqlPersistT m ()
setTaskStatusDB now taskId status = updateWhere
  [ TaskDataId ==. TaskDataKey taskId, TaskDataStatus <-. ["queued", "running"] ]
  [ TaskDataStatus =. status, TaskDataLastUpdate =. now, TaskDataLastStatusChange =. now ]

touchTaskDB :: MonadIO m => Int -> Text -> SqlPersistT m ()
touchTaskDB now taskId = updateWhere
  [ TaskDataId ==. TaskDataKey taskId, TaskDataStatus <-. ["queued", "running"] ]
  [ TaskDataLastUpdate =. now ]

hasTaskConflict :: MonadIO m => Text -> SqlPersistT m Bool
hasTaskConflict key = exists [ TaskDataConfictKey ==. Just key, TaskDataStatus <-. ["queued", "running"] ]
