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
    , ScriptPurposeIndexInBatch (..)
    , SubTransactionReference (..)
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
import qualified Test.Cardano.Ledger.Alonzo.Arbitrary as Ledger

import Test.Cardano.Ledger.Conway.Arbitrary
    ()
import Test.Cardano.Ledger.Dijkstra.Arbitrary
    ()

instance Arbitrary ScriptPurposeIndexInAnyEra where
    arbitrary = oneof
        [ ScriptPurposeIndexInAnyEra . (ShelleyBasedEraAlonzo,) <$> arbitrary
        , ScriptPurposeIndexInAnyEra . (ShelleyBasedEraBabbage,) <$> arbitrary
        , ScriptPurposeIndexInAnyEra . (ShelleyBasedEraConway,) <$> arbitrary
        , ScriptPurposeIndexInAnyEra . (ShelleyBasedEraDijkstra,) <$> arbitrary
        ]

instance Arbitrary ScriptPurposeIndexInBatch where
    arbitrary = ScriptPurposeIndexInBatch <$> arbitrary <*> arbitrary

instance Arbitrary SubTransactionReference where
    arbitrary = SubTransactionReference <$> arbitrary <*> arbitrary

instance Arbitrary RewardAccountSummary where
    arbitrary = genericArbitrary

instance (AlonzoEraScript era, EraPlutusContext era) => Arbitrary (Ledger.PlutusScript era) where
  arbitrary = do
    lang <- elements (toList (supportedLanguages @era))
    Ledger.genPlutusScript lang
