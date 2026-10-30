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
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE MultiParamTypeClasses      #-}
module Config
  ( AppT(..)
  , Config(..)
  , defaultLogF
  , filterLogF
  , runClientApp
  , appTIO
  , positiveSetting
  ) where

import           Api.Keycloak.Token
import           Control.Concurrent.STM (TVar)
import           Control.Monad.Except   (MonadError)
import           Control.Monad.IO.Class
import           Control.Monad.Logger
import           Control.Monad.Reader
import           Data.ByteString.Char8  (unpack)
import           Data.Text              (Text)
import           Data.Word              (Word64)
import           Database.Redis
import qualified Network.AMQP           as R
import           Redis.Common
import           Servant
import           Servant.Client
import           Service.Environment
import           Task                   (CleanupBudget)
import           Text.Read              (readMaybe)

type LogFunction = Loc -> LogSource -> LogLevel -> LogStr -> IO ()

newtype AppT a = AppT { runApp :: ReaderT Config IO a }
  deriving (Functor, Applicative, Monad, MonadIO, MonadReader Config)

appTIO :: AppT a -> Config -> IO a
appTIO m cfg = flip runReaderT cfg $ runApp m

instance MonadLoggerIO AppT where
  askLoggerIO = asks logFunction

instance MonadLogger AppT where
  monadLoggerLog loc src level msg = do
    f <- asks logFunction
    liftIO $ f loc src level (toLogStr msg)

data Config = Config
  { logFunction          :: !LogFunction
  , serviceCredentials   :: !(Text, Text)
  , authToken            :: !(TokenVariable Text)
  , authEnv              :: !ClientEnv
  , authFunctions        :: TokenVariableFunctions Text
  , redisConnection      :: !Connection
  , deploymentEnv        :: !ClientEnv
  , jobserviceApiEnv     :: !ClientEnv
  , clusterEnv           :: !ClientEnv
  , lokiEnv              :: !ClientEnv
  , deploySDNZone        :: !Text
  , rabbitConnection     :: !R.Connection
  , maxDeployments       :: !Int
  , taskExecutionTimeout :: !Int
  , taskCleanupBudget    :: !(Maybe CleanupBudget)
  , taskStartedAt        :: !(Maybe (TVar (Maybe Word64)))
  , retryExchange        :: !Text
  , retryDelayMs         :: !Int
  }

instance ServiceEnvironment Config where
  getEnvFor AuthService       = asks authEnv
  getEnvFor DeploymentService = asks deploymentEnv
  getEnvFor JobserviceAPI     = asks jobserviceApiEnv
  getEnvFor ClusterManager    = asks clusterEnv
  getEnvFor Loki              = asks lokiEnv
  getEnvFor _                 = error "Undefined environment"

instance RedisConnection Config where
  getRedisConnection = redisConnection

instance HasTokenVariable Config Text where
  getTokenVariable = authToken
  getTokenFunctions = authFunctions

runClientApp :: ClientEnv -> ClientM a -> AppT (Either ClientError a)
runClientApp env m = liftIO $ runClientM m env

defaultLogF :: LogFunction
defaultLogF loc src level msg = (putStr . unpack . fromLogStr) (defaultLogStr loc src level msg)

filterLogF :: LogLevel -> LogFunction
filterLogF compareLevel loc src level msg = when (level >= compareLevel) $ defaultLogF loc src level msg

positiveSetting :: String -> Int -> Int -> Maybe String -> Either String Int
positiveSetting name fallback upper raw = case maybe (Just $ toInteger fallback) readMaybe raw of
  Just value | value > 0 && value <= toInteger upper -> Right $ fromInteger value
  _ -> Left $ name <> " must be an integer between 1 and " <> show upper
