{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Monad (unless, forM_)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Logger (runNoLoggingT)
import Database
import Database.Persist.Sqlite
import Jobservice.Models

main :: IO ()
main = runNoLoggingT $ runSqlite ":memory:" $ do
  runMigration migrateAll
  let now = 10000
      task status updated = TaskData
        { taskDataConfictKey = Just "conflict"
        , taskDataStatus = status
        , taskDataTimestamp = 1
        , taskDataAuthor = Nothing
        , taskDataGroup = Nothing
        , taskDataTemplateId = 0
        , taskDataTask = JobserviceUpdateUsedImages
        , taskDataMetadata = Nothing
        , taskDataLastStatusChange = updated
        , taskDataLastUpdate = updated
        }
      assert label ok = liftIO $ unless ok $ fail label
  insertKey (TaskDataKey "queued") $ task "queued" 1
  insertKey (TaskDataKey "stale") $ task "running" (now - 301)
  insertKey (TaskDataKey "live") $ task "running" (now - 1)
  forM_ ["completed", "failed", "cancelled"] $ \status ->
    insertKey (TaskDataKey status) $ task status (now - 601)
  cleanupTasks 300 now
  queued <- get $ TaskDataKey "queued"
  assert "queued task survives long consumer outage" $ fmap taskDataStatus queued == Just "queued"
  stale <- get $ TaskDataKey "stale"
  assert "inactive task explicitly cancelled" $ fmap taskDataStatus stale == Just "cancelled"
  assert "cancellation retains a fresh timestamp" $ fmap taskDataLastUpdate stale == Just now
  live <- get $ TaskDataKey "live"
  assert "live task retained" $ fmap taskDataStatus live == Just "running"
  forM_ ["completed", "failed", "cancelled"] $ \status -> do
    row <- get $ TaskDataKey status
    assert "old terminal task removed" $ case row of Nothing -> True; Just _ -> False
  setTaskStatusDB (now+1) "stale" "running"
  staleAfter <- get $ TaskDataKey "stale"
  assert "late worker cannot resurrect cancelled task" $ fmap taskDataStatus staleAfter == Just "cancelled"
  touchTaskDB (now+1) "stale"
  staleTouched <- get $ TaskDataKey "stale"
  assert "polling does not retain terminal record forever" $ fmap taskDataLastUpdate staleTouched == Just now
  hasTaskConflict "conflict" >>= assert "active task blocks conflict key"
  setTaskStatusDB (now+1) "queued" "completed"
  setTaskStatusDB (now+1) "live" "failed"
  hasTaskConflict "conflict" >>= assert "terminal records do not block resubmission" . not
  setTaskStatusDB (now+2) "live" "completed"
  failed <- get $ TaskDataKey "live"
  assert "late success cannot overwrite failure" $ fmap taskDataStatus failed == Just "failed"
  cleanupTasks 300 (now+602)
  remaining <- count ([] :: [Filter TaskData])
  assert "terminal retention expires" $ remaining == 0
  liftIO $ putStrLn "PASS: queued retention, inactivity cancellation, terminal cleanup and status races"
