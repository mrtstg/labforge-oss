{-# LANGUAGE DataKinds     #-}
{-# LANGUAGE TypeOperators #-}
module Loki.Schema (LokiAPI) where

import           Data.Aeson
import           Servant

type LokiAPI = "loki" :> "api" :> "v1" :> "push" :> ReqBody '[JSON] Value :> PostNoContent
