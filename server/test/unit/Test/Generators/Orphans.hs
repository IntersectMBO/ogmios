-- This Source Code Form is subject to the terms of the Mozilla Public
-- License, v. 2.0. If a copy of the MPL was not distributed with this
-- file, You can obtain one at http://mozilla.org/MPL/2.0/.

{-# OPTIONS_GHC -fno-warn-orphans #-}
{-# LANGUAGE UndecidableInstances #-}

module Test.Generators.Orphans () where

import Ogmios.Prelude

import Cardano.Ledger.Alonzo.Core
    ( AlonzoEraScript (..)
    )
import Cardano.Ledger.Alonzo.Plutus.Context
    ( EraPlutusContext
    , supportedLanguages
    )
import Ogmios.Data.Json.Query
    ( RewardAccountSummary (..)
    )
import Ogmios.Data.Ledger
    ( ScriptPurposeIndexInAnyEra (..)
    )
import Test.QuickCheck
    ( Arbitrary (..)
    , elements
    , oneof
    )
import Test.QuickCheck.Arbitrary.Generic
    ( genericArbitrary
    )

import qualified Cardano.Ledger.Alonzo.Core as Ledger
import qualified Cardano.Ledger.Alonzo.Scripts as Ledger
import qualified Cardano.Ledger.BaseTypes as Ledger
import qualified Cardano.Ledger.Block as Ledger
import qualified Cardano.Protocol.Leios.BlockHeader as Leios
import qualified Cardano.Protocol.Praos.BlockHeader as Praos
import qualified Test.Cardano.Ledger.Alonzo.Arbitrary as Ledger

import Test.Cardano.Ledger.Conway.Arbitrary
    ()
import Test.Cardano.Ledger.Dijkstra.Arbitrary
    ()
import Test.Consensus.Cardano.Generators
    ()

instance Arbitrary ScriptPurposeIndexInAnyEra where
    arbitrary = oneof
        [ ScriptPurposeIndexInAnyEra . (ShelleyBasedEraAlonzo,) <$> arbitrary
        , ScriptPurposeIndexInAnyEra . (ShelleyBasedEraBabbage,) <$> arbitrary
        , ScriptPurposeIndexInAnyEra . (ShelleyBasedEraConway,) <$> arbitrary
        , ScriptPurposeIndexInAnyEra . (ShelleyBasedEraDijkstra,) <$> arbitrary
        ]

instance Arbitrary RewardAccountSummary where
    arbitrary = genericArbitrary

instance (AlonzoEraScript era, EraPlutusContext era) => Arbitrary (Ledger.PlutusScript era) where
  arbitrary = do
    lang <- elements (toList (supportedLanguages @era))
    Ledger.genPlutusScript lang

-- Derived from the Praos header generator, as the ledger's Leios one clashes with it.
instance Arbitrary (Leios.Header StandardCrypto) where
    arbitrary = do
        Praos.Header hBody sig <- arbitrary
        let Ledger.ProtVer major minor = Praos.hbProtVer hBody
        containsLeiosCert <- arbitrary
        ebReferencesAnnouncement <- oneof [pure Ledger.SNothing, Ledger.SJust <$> arbitrary]
        pure $ Leios.Header
            ( Leios.mkHeaderBody (Proxy @DijkstraEra) Leios.HeaderBodyRaw
                { Leios.hbrBlockNo = Praos.hbBlockNo hBody
                , Leios.hbrSlotNo = Praos.hbSlotNo hBody
                , Leios.hbrPrev = Praos.hbPrev hBody
                , Leios.hbrVk = Praos.hbVk hBody
                , Leios.hbrVrfVk = Praos.hbVrfVk hBody
                , Leios.hbrVrfRes = Praos.hbVrfRes hBody
                , Leios.hbrBodySize = Praos.hbBodySize hBody
                , Leios.hbrBodyHash = Praos.hbBodyHash hBody
                , Leios.hbrOCert = Praos.hbOCert hBody
                , Leios.hbrVersionInfo = Ledger.BlockHeaderVersionInfo (Ledger.getVersion32 major) minor
                , Leios.hbrBlockBodyContainsLeiosCert = containsLeiosCert
                , Leios.hbrEbReferencesAnnouncement = ebReferencesAnnouncement
                }
            )
            (coerce sig)
