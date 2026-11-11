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
{-# LANGUAGE QuasiQuotes       #-}
{-# LANGUAGE RecordWildCards   #-}
module Utils where

import           Api
import           Api.Keycloak.Models
import           Api.Keycloak.Models.Introspect
import           Api.Keycloak.Models.User
import           Api.Keycloak.Utils
import           Api.Retry
import           Auth.Client
import           Config
import           Control.Concurrent.STM         (atomically)
import           Control.Concurrent.STM.TVar
import           Control.Monad.Reader
import           Data.Aeson
import qualified Data.ByteString.Lazy.Char8     as LBS
import qualified Data.Map                       as M
import           Data.Maybe
import           Data.Text                      (Text)
import           Data.Text.Encoding
import           Deployment.Models.Deployment
import           Jobservice.Models
import           Service.Environment
import           Text.Blaze.Html
import           Text.Hamlet
import           Text.Printf

prettyEncode :: (ToJSON a) => a -> String
prettyEncode = printf "%s" . decodeUtf8 . LBS.toStrict . encode

addMessageToSession :: IntrospectResponse -> Text -> AppT ()
addMessageToSession InactiveToken _      = pure ()
addMessageToSession (ActiveToken { .. }) msg = do
  case tokenUUID of
    Nothing -> pure ()
    (Just uuid) -> do
      messages <- asks sessionMessages >>= liftIO . readTVarIO
      case M.lookup uuid messages of
        Nothing -> do
          asks sessionMessages >>= \x -> liftIO . atomically $ modifyTVar x (M.insert uuid [msg])
        (Just oldValue) -> do
          asks sessionMessages >>= \x -> liftIO . atomically $ modifyTVar x (M.insert uuid $ oldValue ++ [msg])
      pure ()

prettyTaskStatus :: Text -> Html
prettyTaskStatus "running"   = [shamlet|<b> Выполняется|]
prettyTaskStatus "queued"    = [shamlet|<i> В очереди|]
prettyTaskStatus "cancelled" = [shamlet|<span> Тайм-аут|]
prettyTaskStatus "completed" = [shamlet|<span> Завершена|]
prettyTaskStatus anyOther    = [shamlet|<span> #{anyOther}|]

prettyDeployStatus :: DeploymentStatus -> String
prettyDeployStatus Deployed   = "Развернут"
prettyDeployStatus Deploying  = "Развертывается"
prettyDeployStatus Destroying = "Удаляется"
prettyDeployStatus Failed     = "Ошибка"
prettyDeployStatus Created    = "Ожидает развертывания"

unpackPage :: Maybe Int -> Int
unpackPage = max 1 . fromMaybe 1

describeJobserviceTaskKind :: JobserviceMessage -> Text
describeJobserviceTaskKind (JobserviceRunChecks {}) = "Выполнение проверки стенда"
describeJobserviceTaskKind (JobserviceAllocateNode {}) = "Выделение данных развертывания"
describeJobserviceTaskKind (JobserviceUpdateUsedImages {}) = "Обновление кеша использованных образов"
describeJobserviceTaskKind (JobserviceDeployInstance {}) = "Развертывание стенда"
describeJobserviceTaskKind (JobserviceDestroyInstance {}) = "Уничтожение стенда"
describeJobserviceTaskKind (JobservicePower {deploymentPower=powerOn}) = if powerOn then "Включение виртуальных машин" else "Выключение виртуальных машин"
describeJobserviceTaskKind (JobserviceRollback {deploymentSnapshot=snapshot}) = "Откат к снапшоту " <> snapshot
describeJobserviceTaskKind (JobserviceSnapshot {deploymentSnapshot=snapshot,deploymentDelete=doDelete}) = if doDelete then "Удаление снапшота " <> snapshot else "Создание снапшота " <> snapshot

gatherUserNames :: M.Map Text BriefUser -> M.Map Text Text
gatherUserNames usersMap = let
  namesMap = M.map briefDisplayName usersMap
  userNames = map snd $ M.toList namesMap
  repeatableNames = filter (\x -> length (filter (==x) userNames) > 1) userNames
  in M.fromList . map (\(k, v) -> (k, if v `elem` repeatableNames then v <> " (" <> maybe "" userUsername (M.lookup k usersMap) <> ")" else v)) . M.toList $ namesMap

gatherUsers :: [Text] -> AppT (M.Map Text BriefUser)
gatherUsers userIds = do
  authEnv <- asks $ getEnvFor AuthService
  genericClientLoseGather userIds (\uid -> withTokenVariable' $ \t -> defaultRetryClientC authEnv $ getUserBriefInfo uid (BearerWrapper t))

prettifyTaskLifetime :: Int -> String
prettifyTaskLifetime seconds | seconds < 60 = show seconds <> " с."
                             | seconds > 60 && seconds < 60 * 60 = show (seconds `div` 60) <> " м. " <> show (seconds `mod` 60) <> " с."
                             | otherwise = do
                               let minutes = seconds `div` 60
                               let hours = minutes `div` 60
                               show hours <> "ч. " <> show (minutes - hours * 60) <> "м. " <> show seconds <> " с."
