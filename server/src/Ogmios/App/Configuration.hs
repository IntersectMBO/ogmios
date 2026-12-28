--  This Source Code Form is subject to the terms of the Mozilla Public
--  License, v. 2.0. If a copy of the MPL was not distributed with this
--  file, You can obtain one at http://mozilla.org/MPL/2.0/.

{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}

{-# OPTIONS_GHC -fno-warn-orphans #-}

module Ogmios.App.Configuration
    (
    -- * Configuration
    Configuration (..)
    , IncludeCbor (..)
    , MetadataFormat (..)
    , includeAllCbor
    , omitOptionalCbor
    , Severity (..)

    -- * Genesis Configurations
    , lookupNodeConfig
    , readByronGenesis
    , readShelleyGenesis
    , readAlonzoGenesis
    , readConwayGenesis
    , readDijkstraGenesis

    -- * NetworkParameters
    , NetworkParameters (..)
    , NetworkMagic (..)
    , EpochSlots (..)
    , SystemStart (..)
    , mkSystemStart

    -- * Logging
    , TraceConfiguration (..)
    ) where

import Ogmios.Prelude

import Cardano.Chain.Slotting
    ( EpochSlots (..)
    )
import Control.Arrow
    ( left
    )
import Data.Aeson
    ( FromJSON
    , ToJSON
    , genericToEncoding
    )
import Data.Aeson.Key
    ( Key
    )
import Data.Aeson.Lens
    ( _Array
    , _JSON'
    , _String
    , _Value
    , key
    )
import Data.Time.Clock.POSIX
    ( posixSecondsToUTCTime
    )
import Ogmios.Control.MonadLog
    ( HasSeverityAnnotation (..)
    , Severity (..)
    )
import Ogmios.Data.Json.Prelude
    ( IncludeCbor (..)
    , MetadataFormat (..)
    , includeAllCbor
    , omitOptionalCbor
    )
import Ogmios.Data.Json.Query
    ( GenesisConfig
    )
import Ouroboros.Consensus.BlockchainTime.WallClock.Types
    ( SystemStart (..)
    )
import Ouroboros.Network.Magic
    ( NetworkMagic (..)
    )
import System.FilePath
    ( replaceFileName
    )

import qualified Cardano.Chain.Genesis as Byron
import qualified Cardano.Ledger.Alonzo.Genesis as Ledger
import qualified Cardano.Ledger.Api as Ledger
import qualified Cardano.Ledger.Plutus as Ledger
import qualified Data.Aeson as Json
import qualified Data.Aeson.Key as Key
import qualified Data.Map as Map
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Yaml as Yaml

data Configuration = Configuration
    { nodeSocket :: !FilePath
    , nodeConfig :: !FilePath
    , serverHost :: !String
    , serverPort :: !Int
    , connectionTimeout :: !Int
    , maxInFlight :: !Int
    , includeCbor :: !IncludeCbor
    , metadataFormat :: !MetadataFormat
    , strictRpc :: !Bool
    } deriving (Generic, Eq, Show)

data NetworkParameters = NetworkParameters
    { networkMagic :: !NetworkMagic
    , systemStart :: !SystemStart
    , slotsPerEpoch :: !EpochSlots
    } deriving stock (Generic, Eq, Show)
      deriving anyclass (ToJSON)

mkSystemStart :: Int -> SystemStart
mkSystemStart =
    SystemStart . posixSecondsToUTCTime . toPicoResolution . toEnum
  where
    toPicoResolution = (*1000000000000)

-- | Look up a genesis file setting of the node configuration. Since
-- cardano-node 11.2.0, the setting sits in the @Protocol@ section under
-- @Configuration@; before cardano-node 12, the Dijkstra genesis sits in the
-- @Testing@ section. The node also accepts it loose under @Configuration@, or
-- at the top level as before.
lookupNodeConfig :: Key -> Json.Value -> Maybe Text
lookupNodeConfig k nodeConfig = asum
    [ inSection "Protocol"
    , guard (k == "DijkstraGenesisFile") *> inSection "Testing"
    , nodeConfig ^? key "Configuration" . key k . _String
    , nodeConfig ^? key k . _String
    ]
  where
    inSection section =
        nodeConfig ^? key "Configuration" . key section . key k . _String

readByronGenesis :: MonadIO m => FilePath -> m (GenesisConfig ByronEra)
readByronGenesis configFile = do
    nodeConfig <- Yaml.decodeFileThrow @_ @Json.Value configFile
    case lookupNodeConfig "ByronGenesisFile" nodeConfig of
        Nothing ->
            liftIO $ fail "Missing 'ByronGenesisFile' from node's configuration."
        Just (toString -> genesisFile) -> do
            result <- runExceptT (fst <$> Byron.readGenesisData (replaceFileName configFile genesisFile))
            case result of
                Left e ->
                  liftIO $ fail ("Invalid Byron genesis configuration: " <> show e)
                Right genesisConfig ->
                    return genesisConfig

readShelleyGenesis :: MonadIO m => FilePath -> m (GenesisConfig ShelleyEra)
readShelleyGenesis configFile = do
    nodeConfig <- Yaml.decodeFileThrow @_ @Json.Value configFile
    case lookupNodeConfig "ShelleyGenesisFile" nodeConfig of
        Nothing ->
            liftIO $ fail "Missing 'ShelleyGenesisFile' from node's configuration."
        Just (toString -> genesisFile) -> do
            Yaml.decodeFileThrow (replaceFileName configFile genesisFile)

readAlonzoGenesis :: MonadIO m => FilePath -> m (GenesisConfig AlonzoEra)
readAlonzoGenesis configFile = do
    nodeConfig <- Yaml.decodeFileThrow @_ @Json.Value configFile
    case lookupNodeConfig "AlonzoGenesisFile" nodeConfig of
        Nothing ->
            liftIO $ fail "Missing 'AlonzoGenesisFile' from node's configuration."
        Just (toString -> genesisFile) -> do
            -- The ledger's AlonzoGenesis JSON deserializer (parseCostModels with
            -- isLenient=False in cardano-ledger-core) requires the PlutusV1 cost
            -- model to contain exactly `costModelInitParamCount PlutusV1` (= 166)
            -- entries, regardless of whether the cost model is encoded as an
            -- array or a key-value map. When encoded as a map, every name in
            -- `costModelInitParamNames PlutusV1` must additionally be present.
            --
            -- Canonical Alonzo genesis files (mainnet, preview, preprod) ship
            -- with exactly those 166 entries, so the decoder accepts them as-is
            -- and this round-trip is a no-op for them. The workaround below is
            -- only useful when a custom genesis is missing some init names:
            -- `withFutureParameters` inserts placeholder zeros to reach 166 so
            -- the decoder succeeds, and `withoutFutureParameters` then strips
            -- those placeholders back off the resulting CostModel by
            -- restricting to the names that were actually present in the input.
            --
            -- A genesis with more than 166 entries is not handled here — the
            -- count check would still fail since we never prune extras before
            -- decoding.
            --
            -- The `extraConfig` field of AlonzoGenesis is intentionally left
            -- untouched: its FromJSON is invoked with isLenient=True, so it
            -- skips the count check (a cost model written with names must
            -- still have every name). It's primarily a testing affordance.
            --
            -- A PlutusV1 cost model written as an array, as cardano-testnet
            -- writes it, has no names to fill in, so the genesis is decoded
            -- as is.
        
            value :: Yaml.Value <- Yaml.decodeFileThrow (replaceFileName configFile genesisFile)

            case value ^? key "costModels" . key "PlutusV1" . _Array of
                Just{} ->
                    liftIO $ Yaml.decodeThrow (Yaml.encode value)
                Nothing -> do
                    let (costModelsWithFutureParams, sourceParamNames) = withFutureParameters (value ^. getter)
                          where
                            getter = key "costModels" . key "PlutusV1" . _JSON'

                    let valueWithPlaceholders = value & setter .~ Json.toJSON costModelsWithFutureParams
                          where
                            setter = key "costModels" . key "PlutusV1" . _Value

                    genesis <- liftIO $ Yaml.decodeThrow (Yaml.encode valueWithPlaceholders)

                    pure (withoutFutureParameters sourceParamNames genesis)
  where
    withFutureParameters :: Map Text Int64  -> (Map Text Int64, Set Text)
    withFutureParameters genesisParams = foldr
        (\paramName (params, sourceParamNames) ->
            case Map.lookup paramName params of
              Just{} -> (params, Set.insert paramName sourceParamNames)
              Nothing -> (Map.insert paramName 0 params, sourceParamNames)
        )
        (genesisParams, Set.empty)
        allV1ParamNames

    allV1ParamNames :: [Text]
    allV1ParamNames = Ledger.costModelInitParamNames Ledger.PlutusV1

    withoutFutureParameters :: Set Text -> GenesisConfig AlonzoEra -> GenesisConfig AlonzoEra
    withoutFutureParameters sourceParamNames config =
        let
            inner = Ledger.unAlonzoGenesisWrapper config
            prunedV1 = either (error . show) identity
                     . Ledger.mkCostModel Ledger.PlutusV1
                     . Map.elems
                     . (`Map.restrictKeys` sourceParamNames)
                     . Ledger.costModelToMap
                     $ Ledger.uappPlutusV1CostModel inner
         in
            config { Ledger.unAlonzoGenesisWrapper = inner { Ledger.uappPlutusV1CostModel = prunedV1 } }


readConwayGenesis :: MonadIO m => FilePath -> m (Either Text (GenesisConfig ConwayEra))
readConwayGenesis =
    readGenesis "ConwayGenesisFile"

readDijkstraGenesis :: MonadIO m => FilePath -> m (Either Text (GenesisConfig DijkstraEra))
readDijkstraGenesis =
    readGenesis "DijkstraGenesisFile"

readGenesis :: (MonadIO m, FromJSON genesis) => Key -> FilePath -> m (Either Text genesis)
readGenesis genesisKey configFile = do
    parseConfigResult <- liftIO $ Yaml.decodeFileEither @Json.Value configFile
    case parseConfigResult of
        Left e -> do
            pure $ Left $
                "Invalid (non-JSON or non-YAML) or missing node's configuration file: " <> formatParseException e
        Right nodeConfig ->
            case lookupNodeConfig genesisKey nodeConfig of
                Nothing ->
                    pure $ Left $ "Missing '" <> Key.toText genesisKey <> "' from node's configuration."
                Just (toString -> genesisFile) -> do
                    parseGenesisResult <- liftIO $ Yaml.decodeFileEither (replaceFileName configFile genesisFile)
                    pure $ left
                        (\e ->
                            "Could not decode the genesis configuration probably \
                            \because of a mismatch between the configuration and \
                            \the current version of the underlying ledger library \
                            \in-use in Ogmios: " <> formatParseException e
                        )
                        parseGenesisResult
  where
    formatParseException :: Yaml.ParseException -> Text
    formatParseException
        = T.dropWhileEnd (== '.')
        . T.replace "Error in $[" "invalid item ["
        . T.replace "Error in $: " ""
        . T.replace "Error in $: key" "field"
        . T.replace "\n" " "
        . T.replace "Aeson exception:\n" ""
        . toText
        . Yaml.prettyPrintParseException

deriving newtype instance ToJSON EpochSlots
deriving newtype instance ToJSON NetworkMagic

--
-- Logging
--

data TraceConfiguration where
    ConfigurationNetwork
        :: { networkParameters :: NetworkParameters }
        -> TraceConfiguration
    deriving stock (Generic, Show)

instance ToJSON TraceConfiguration where
    toEncoding =
        genericToEncoding Json.defaultOptions

instance HasSeverityAnnotation TraceConfiguration where
    getSeverityAnnotation = \case
        ConfigurationNetwork{} -> Info
