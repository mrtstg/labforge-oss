module Kroki.Client
  ( renderInstanceDiagram
  , renderTemplateDiagram
  ) where

import           Data.Proxy
import           Kroki.Schema
import           Servant
import           Servant.Client

api :: Proxy RenderAPI
api = Proxy

renderInstanceDiagram :<|> renderTemplateDiagram = client api
