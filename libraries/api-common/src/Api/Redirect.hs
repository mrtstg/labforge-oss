{-# LANGUAGE FlexibleContexts  #-}
{-# LANGUAGE OverloadedStrings #-}
module Api.Redirect
  ( redirectTo
  , tempRedirectTo
  , redirectSeeOther
  ) where

import           Control.Monad.Except
import qualified Data.ByteString.Char8 as BS
import           Servant

redirectSeeOther :: (MonadError ServerError m) => String -> m a
redirectSeeOther location = throwError $ err303 { errHeaders = [("Location", BS.pack location)] }

redirectTo :: (MonadError ServerError m) => String -> m a
redirectTo location = throwError $ err301 { errHeaders = [("Location", BS.pack location)] }

tempRedirectTo :: (MonadError ServerError m) => String -> m a
tempRedirectTo location = throwError $ err307 { errHeaders = [("Location", BS.pack location)] }
