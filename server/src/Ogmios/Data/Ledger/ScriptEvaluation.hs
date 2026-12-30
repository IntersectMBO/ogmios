--  This Source Code Form is subject to the terms of the Mozilla Public
--  License, v. 2.0. If a copy of the MPL was not distributed with this
--  file, You can obtain one at http://mozilla.org/MPL/2.0/.

module Ogmios.Data.Ledger.ScriptEvaluation
    ( evalStAnnTxExUnits
    ) where

import Ogmios.Prelude

import Cardano.Ledger.Alonzo.Core
    ( EraTx (..)
    , hoistPlutusPurpose
    , rdmrsTxWitsL
    )
import Cardano.Ledger.Alonzo.Plutus.Context
    ( ContextError
    , EraPlutusContext (..)
    , LedgerTxInfo (..)
    )
import Cardano.Ledger.Alonzo.Plutus.TxInfo
    ( AlonzoContextError
    , mkPlutusWithContext
    )
import Cardano.Ledger.Alonzo.Scripts
    ( lookupPlutusScript
    , plutusScriptLanguage
    , toAsItem
    , toAsIx
    )
import Cardano.Ledger.Alonzo.Tx
    ( AlonzoEraTx
    )
import Cardano.Ledger.Alonzo.TxWits
    ( unRedeemersL
    )
import Cardano.Ledger.Alonzo.UTxO
    ( AlonzoEraUTxO (..)
    , AlonzoScriptsNeeded (..)
    )
import Cardano.Ledger.Api
    ( RedeemerReport
    , TransactionScriptFailure (..)
    )
import Cardano.Ledger.BaseTypes
    ( Inject
    , ProtVer (..)
    )
import Cardano.Ledger.Plutus.CostModels
    ( CostModels
    , costModelsValid
    )
import Cardano.Ledger.Plutus.Evaluate
    ( evaluatePlutusWithContext
    )
import Cardano.Ledger.Plutus.ExUnits
    ( ExUnits
    )
import Cardano.Ledger.Plutus.TxInfo
    ( exBudgetToExUnits
    )
import Cardano.Ledger.State
    ( EraUTxO (..)
    , ScriptsProvided (..)
    )

import qualified Data.Map as Map
import qualified PlutusLedgerApi.Common as Plutus

-- NOTE: A copy of the function in https://github.com/IntersectMBO/cardano-ledger/pull/6360.
-- Delete it once a ledger release exports it.

-- | Evaluate the redeemers of one transaction, at either level.
evalStAnnTxExUnits
    :: forall l era.
        ( AlonzoEraTx era
        , AlonzoEraUTxO era
        , EraPlutusContext era
        , ScriptsNeeded era ~ AlonzoScriptsNeeded era
        , Inject (AlonzoContextError era) (ContextError era)
        )
    => StAnnTx l era
        -- ^ The annotated transaction
    -> ExUnits
        -- ^ The maximum execution units of a transaction, given to every script
    -> CostModels
        -- ^ The cost models of the protocol parameters
    -> RedeemerReport era
evalStAnnTxExUnits stAnnTx maxBudget costModelsArg =
    Map.mapWithKey findAndCount rdmrs
  where
    rdmrs = stAnnTx ^. txStAnnTxG . witsTxL . rdmrsTxWitsL . unRedeemersL
    ledgerTxInfo = ledgerTxInfoStAnnTx stAnnTx
    txInfoResult = mkTxInfoResult ledgerTxInfo
    protVer = ltiProtVer ledgerTxInfo
    costModels = costModelsValid costModelsArg
    ScriptsProvided scriptsProvided = scriptsProvidedStAnnTx stAnnTx
    AlonzoScriptsNeeded scriptsNeeded = scriptsNeededStAnnTx stAnnTx

    purposeToScriptHash = Map.fromList
        [ (hoistPlutusPurpose toAsIx purpose, (purpose, scriptHash))
        | (purpose, scriptHash) <- scriptsNeeded
        ]

    resolved = Map.map
        (\(purpose, scriptHash) ->
            ( hoistPlutusPurpose toAsItem purpose
            , lookupPlutusScript scriptHash scriptsProvided
            , scriptHash
            )
        )
        purposeToScriptHash

    findAndCount pointer (redeemerData, exUnits) = do
        (purpose, scriptHash) <-
            maybeToRight (RedeemerPointsToUnknownScriptHash pointer)
                $ Map.lookup pointer purposeToScriptHash
        script <-
            maybeToRight (MissingScript pointer resolved)
                $ lookupPlutusScript scriptHash scriptsProvided
        let lang = plutusScriptLanguage script
        costModel <-
            maybeToRight (NoCostModelInLedgerState lang)
                $ Map.lookup lang costModels
        plutusWithContext <-
            first ContextError
                $ mkPlutusWithContext
                    (mkSupportedPlutusRunnable (pvMajor protVer) script)
                    purpose
                    ledgerTxInfo
                    txInfoResult
                    redeemerData
                    maxBudget
                    costModel
        case evaluatePlutusWithContext Plutus.Verbose plutusWithContext of
            (logs, Left err) ->
                Left $ ValidationFailure exUnits err logs plutusWithContext
            (_, Right budget) ->
                maybeToRight (IncompatibleBudget budget) $ exBudgetToExUnits budget
