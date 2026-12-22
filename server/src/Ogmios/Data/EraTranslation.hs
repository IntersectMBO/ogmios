--  This Source Code Form is subject to the terms of the Mozilla Public
--  License, v. 2.0. If a copy of the MPL was not distributed with this
--  file, You can obtain one at http://mozilla.org/MPL/2.0/.

{-# LANGUAGE UndecidableInstances #-}

-- TODO(dijkstra): warnings disabled while the AlonzoTx Upgrade instance is stubbed
-- (AlonzoTx now has kind `TxLevel -> Type -> Type` in cardano-ledger 1.20).
{-# OPTIONS_GHC -Wno-unused-imports -Wno-unused-top-binds -Wno-incomplete-patterns #-}

-- | Provides translation of types across the current era and the latest era.
module Ogmios.Data.EraTranslation
    ( -- * Type Families
      MostRecentEra
    , BlockEra

      -- * GADTs
    , MultiEraUTxO (..)
    , MultiEraTxOut  (..)

      -- * Translations
    , Upgrade (..)
    , upgradeGenTx
    , upgradeTxToConway
    , upgradeTxToDijkstra
    ) where

import Ogmios.Prelude

import Cardano.Ledger.Babbage.Tx
    ( AlonzoTx (..)
    )
import Cardano.Ledger.Babbage.TxOut
    ( BabbageTxOut (..)
    )
import Cardano.Ledger.Api.Era 
    ( DijkstraEra
    )
import Cardano.Ledger.Api.Tx.Body
    ( upgradeTxBody
    )
import Cardano.Ledger.Binary
    ( Annotator
    , DecCBOR
    , ToCBOR
    )
import Cardano.Ledger.Core
    ( PreviousEra
    , TopTx
    , Tx
    , TxAuxData
    , TxBody
    , TxWits
    , auxDataTxL
    , binaryUpgradeTxAuxData
    , binaryUpgradeTxBody
    , binaryUpgradeTxWits
    , bodyTxL
    , mkBasicTx
    , upgradeTxOut
    , witsTxL
    )
import Cardano.Ledger.MempoolTx
    ( binaryUpgradeMempoolTx
    )
import Cardano.Ledger.Shelley.UTxO
    ( UTxO (..)
    )
import Control.Arrow
    ( left
    )
import Control.Monad.Trans.Except
    ( runExcept
    )
import Data.Maybe.Strict
    ( StrictMaybe (..)
    )
import Ouroboros.Consensus.Cardano.Block
    ( GenTx (..)
    )
import Ouroboros.Consensus.Shelley.Ledger
    ( ShelleyBlock
    )
import Ouroboros.Consensus.Shelley.Ledger.Mempool
    ( GenTx (..)
    )

import qualified Cardano.Ledger.Alonzo.Tx as Alonzo
import qualified Cardano.Ledger.Babbage.TxBody as Babbage
import qualified Cardano.Ledger.Conway.Core as Conway

type family MostRecentEra block :: Type where
    MostRecentEra (CardanoBlock crypto) = BlockEra (LastElem (CardanoEras crypto))

type family BlockEra block :: Type where
   BlockEra (ShelleyBlock protocol era) = era

class Upgrade (f :: Type -> Type) era where
    type Upgraded f :: Type -> Type
    upgrade :: f (PreviousEra era) -> Upgraded f era

----------
-- TxOut
----------

instance Upgrade BabbageTxOut ConwayEra where
    type Upgraded BabbageTxOut = BabbageTxOut
    upgrade = force . Conway.upgradeTxOut

instance Upgrade BabbageTxOut DijkstraEra where
    type Upgraded BabbageTxOut = BabbageTxOut
    upgrade = force . upgradeTxOut

----------
-- UTxO
----------

instance Upgrade UTxO ConwayEra where
    type Upgraded UTxO = UTxO
    upgrade = force . UTxO . fmap upgrade . unUTxO

instance Upgrade UTxO DijkstraEra where
    type Upgraded UTxO = UTxO
    upgrade = force . UTxO . fmap upgrade . unUTxO

----------
-- Tx
----------

-- | Upgrade a transaction through the binary form of its components, which
-- keeps the bytes that signatures and hashes depend on.
upgradeTxToConway
    :: Tx TopTx BabbageEra
    -> Either Text (Tx TopTx ConwayEra)
upgradeTxToConway = upgradeTopTx

upgradeTxToDijkstra
    :: Tx TopTx ConwayEra
    -> Either Text (Tx TopTx DijkstraEra)
upgradeTxToDijkstra tx = do
    when (tx ^. Alonzo.isPhase2ValidTxL == Alonzo.Phase2Invalid) $
        Left "transactions flagged as phase-2 invalid cannot be upgraded to Dijkstra."
    upgradeTopTx tx

upgradeTopTx
    :: forall era.
        ( Alonzo.AlonzoEraTx era
        , Alonzo.AlonzoEraTx (PreviousEra era)
        , ToCBOR (TxBody TopTx (PreviousEra era))
        , DecCBOR (Annotator (TxBody TopTx era))
        )
    => Tx TopTx (PreviousEra era)
    -> Either Text (Tx TopTx era)
upgradeTopTx tx = left show $ runExcept $ do
    body <- binaryUpgradeTxBody @era $ tx ^. bodyTxL
    wits <- binaryUpgradeTxWits @era $ tx ^. witsTxL
    aux <- traverse (binaryUpgradeTxAuxData @era) $ tx ^. auxDataTxL
    pure $ mkBasicTx body
        & witsTxL .~ wits
        & auxDataTxL .~ aux
        & Alonzo.isPhase2ValidTxL .~ (tx ^. Alonzo.isPhase2ValidTxL)

----------
-- GenTx
----------

upgradeGenTx
    :: GenTx (CardanoBlock StandardCrypto)
    -> Either Text (GenTx (CardanoBlock StandardCrypto))
upgradeGenTx = \case
    GenTxByron _ ->
        Left "cannot upgrade from Byron transaction: too old, use a more recent transaction builder."
    GenTxShelley _ ->
        Left "cannot upgrade from Shelley transaction: too old, use a more recent transaction builder."
    GenTxAllegra _ ->
        Left "cannot upgrade from Allegra transaction: too old, use a more recent transaction builder."
    GenTxMary _ ->
        Left "cannot upgrade from Mary transaction: too old, use a more recent transaction builder."
    GenTxAlonzo (ShelleyTx hash txAlonzo) -> do
        txBabbage <- left show $ runExcept $ binaryUpgradeMempoolTx @BabbageEra txAlonzo
        upgradeGenTx $ GenTxBabbage $ ShelleyTx hash txBabbage
    GenTxBabbage (ShelleyTx hash txBabbage) -> do
        txConway <- left show $ runExcept $ binaryUpgradeMempoolTx @ConwayEra txBabbage
        pure $ GenTxConway $ ShelleyTx hash txConway
    latest@(GenTxConway _)->
        Right latest
    latest@(GenTxDijkstra _)->
        Right latest

-- Era-specific GADTs

data MultiEraUTxO block where
    UTxOInBabbageEra
        :: UTxO BabbageEra
        -> MultiEraUTxO block

    UTxOInConwayEra
        :: UTxO ConwayEra
        -> MultiEraUTxO block

    UTxOInDijkstraEra
        :: UTxO DijkstraEra
        -> MultiEraUTxO block

deriving instance
    ( Eq (UTxO BabbageEra)
    , Eq (UTxO ConwayEra)
    ) => Eq (MultiEraUTxO block)

deriving instance
    ( Show (UTxO BabbageEra)
    , Show (UTxO ConwayEra)
    ) => Show (MultiEraUTxO block)

data MultiEraTxOut block where
    TxOutInBabbageEra
        :: Babbage.BabbageTxOut BabbageEra
        -> MultiEraTxOut block

    TxOutInConwayEra
        :: Babbage.BabbageTxOut ConwayEra
        -> MultiEraTxOut block

    TxOutInDijkstraEra
        :: Babbage.BabbageTxOut DijkstraEra
        -> MultiEraTxOut block

deriving instance
    ( Eq (Babbage.BabbageTxOut BabbageEra)
    , Eq (Babbage.BabbageTxOut ConwayEra)
    , Eq (Babbage.BabbageTxOut DijkstraEra)
    ) => Eq (MultiEraTxOut block)

deriving instance
    ( Show (Babbage.BabbageTxOut BabbageEra)
    , Show (Babbage.BabbageTxOut ConwayEra)
    , Show (Babbage.BabbageTxOut DijkstraEra)
    ) => Show (MultiEraTxOut block)
