{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards   #-}
module Deployment.Models.Stats
  ( DeploymentStats(..)
  , DeploymentExportedCriterion(..)
  ) where

import           Data.Aeson
import           Data.Text  (Text)

data DeploymentExportedCriterion = DeploymentExportedCriterion
  { exportedCriterionName      :: !Text
  , exportedCriterionScore     :: !Int
  , exportedCriterionUserId    :: !Text
  , exportedCriterionUserName  :: !Text
  , exportedCriterionCheckedAt :: !Int
  } deriving (Show, Ord, Eq)

instance FromJSON DeploymentExportedCriterion where
  parseJSON = withObject "DeploymentExportedCriterion" $ \v -> DeploymentExportedCriterion
    <$> v .: "name"
    <*> v .: "score"
    <*> v .: "userId"
    <*> v .: "userName"
    <*> v .: "checkedAt"

instance ToJSON DeploymentExportedCriterion where
  toJSON (DeploymentExportedCriterion { .. }) = object
    [ "name" .= exportedCriterionName
    , "score" .= exportedCriterionScore
    , "userId" .= exportedCriterionUserId
    , "userName" .= exportedCriterionUserName
    , "checkedAt" .= exportedCriterionCheckedAt
    ]

data DeploymentStats = DeploymentStats
  { deployedAmount   :: !Int
  , deployingAmount  :: !Int
  , destroyingAmount :: !Int
  , createdAmount    :: !Int
  , failedAmount     :: !Int
  } deriving (Show, Eq)

instance ToJSON DeploymentStats where
  toJSON (DeploymentStats { .. }) = object
    [ "deployed" .= deployedAmount
    , "deploying" .= deployingAmount
    , "destroying" .= destroyingAmount
    , "created" .= createdAmount
    , "failed" .= failedAmount
    ]

instance FromJSON DeploymentStats where
  parseJSON = withObject "DeploymentStats" $ \v -> DeploymentStats
    <$> v .: "deployed"
    <*> v .: "deploying"
    <*> v .: "destroying"
    <*> v .: "created"
    <*> v .: "failed"
