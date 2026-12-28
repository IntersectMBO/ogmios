-- This Source Code Form is subject to the terms of the Mozilla Public
-- License, v. 2.0. If a copy of the MPL was not distributed with this
-- file, You can obtain one at http://mozilla.org/MPL/2.0/.

module Ogmios.App.Protocol.TxSubmissionSpec
    ( spec
    ) where

import Cardano.Ledger.Babbage.TxOut
    ( BabbageTxOut (..)
    )
import Cardano.Ledger.Coin
    ( Coin (..)
    )
import Cardano.Ledger.Mary.Value
    ( MaryValue (..)
    )
import Cardano.Ledger.MempoolTx.Internal
    ( MempoolTx (UnsafeMkMempoolTx)
    )
import Ogmios.App.Protocol.TxSubmission
    ( ExecutionUnitsEvaluator (..)
    , SomeEvaluationInAnyEra (..)
    , newEvaluateTransactionResponse
    , newExecutionUnitsEvaluator
    )
import Ogmios.Control.MonadAsync
    ( MonadAsync (..)
    )
import Ogmios.Control.MonadLog
    ( nullTracer
    )
import Ogmios.Data.EraTranslation
    ( MultiEraUTxO (..)
    , Upgrade (..)
    , upgradeTxToConway
    , upgradeTxToDijkstra
    )
import Ogmios.Data.Ledger.ScriptFailure
    ( EvaluateTransactionError (..)
    )
import Cardano.Ledger.Core
    ( SubTx
    , TopTx
    , inputsTxBodyL
    , mkBasicTx
    , mkBasicTxBody
    , outputsTxBodyL
    , txIdTx
    )
import Cardano.Ledger.Dijkstra.TxBody
    ( subTransactionsTxBodyL
    )
import Cardano.Slotting.Slot
    ( SlotNo (..)
    )
import Ogmios.Data.Protocol.TxSubmission
    ( Tx
    , TxIn (..)
    , UTxO (..)
    , mergeUtxo
    , utxoFromMempool
    )
import Data.SOP.Strict
    ( NS (..)
    )
import Ouroboros.Consensus.Cardano.Block
    ( CardanoBlock
    , GenTx (..)
    )
import Ouroboros.Consensus.HardFork.Combinator
    ( LocalTxMonitorTx (HardForkLocalTxMonitorTx)
    , OneEraLocalTxMonitorTx (..)
    )
import Ouroboros.Consensus.Shelley.Ledger.Mempool
    ( LocalTxMonitorTx (ShelleyLocalTxMonitorTx)
    , mkShelleyTx
    )
import Ouroboros.Network.Protocol.LocalTxMonitor.Client
    ( LocalTxMonitorClient (..)
    )
import GHC.Conc
    ( BlockReason (..)
    , ThreadStatus (..)
    , threadStatus
    , yield
    )
import Ogmios.Prelude hiding
    ( Era
    )

import Test.Generators
    ( genUtxoBabbage
    , shrinkUtxo
    )
import Test.Hspec
    ( Spec
    , context
    , it
    , parallel
    , shouldReturn
    , shouldSatisfy
    )
import Test.Hspec.QuickCheck
    ( prop
    )
import Test.QuickCheck
    ( Arbitrary (..)
    , Property
    , conjoin
    , counterexample
    , cover
    , forAllBlind
    , forAllShrinkBlind
    , listOf1
    , suchThat
    , vectorOf
    , (===)
    , (==>)
    )

import qualified Cardano.Ledger.Alonzo.Tx as Alonzo
import qualified Data.Map as Map
import qualified Data.OMap.Strict as OMap
import qualified Data.Set as Set
import qualified Ouroboros.Network.Protocol.LocalTxMonitor.Client as LMM

type Tx' = Tx TopTx BabbageEra
type TxOut' = BabbageTxOut BabbageEra

spec :: Spec
spec = parallel $ do
    context "newEvaluateTransactionResponse" $ do
        prop "resulting UTxO is the union of network <> user-defined" prop_merge
        prop "succeeds when fully identical" prop_coherent_intersection
        prop "fails on ambiguous intersection" prop_ambiguous_intersection
        prop "upgrades Babbage arguments to a Dijkstra network" prop_babbage_to_dijkstra
        it "fails to upgrade a phase-2 invalid Babbage transaction to Dijkstra" spec_phase2_invalid_to_dijkstra
        it "fails on arguments of a later era than the network" spec_later_era_than_network

    context "mergeUtxo" $ do
        prop "keeps both sides when the eras differ" prop_merge_across_eras
        prop "keeps the first argument on a shared key, upgraded" prop_merge_first_wins_across_eras

    context "utxoFromMempool" $ do
        prop "keeps earlier outputs when a Dijkstra transaction follows a Conway one" prop_mempool_across_eras
        prop "removes the inputs and adds the outputs of sub-transactions" prop_mempool_sub_transactions

    context "newExecutionUnitsEvaluator" $ do
        it "waits for the first snapshot of the mempool, then reads each new one" spec_mempool_snapshots

prop_merge :: Property
prop_merge =
    forAllShrinkBlind genUtxoBabbage shrinkUtxo $ \(UTxO utxoNetwork) ->
    forAllShrinkBlind genUtxoBabbage shrinkUtxo $ \(UTxO utxoUser) ->
    forAllBlind arbitrary $ \tx ->
        (utxoNetwork /= utxoUser || null utxoNetwork) ==>
            property utxoNetwork utxoUser tx
                & cover 1 (null utxoNetwork) "network = ø"
                & cover 1 (null utxoUser) "user = ø"
                & cover 1 (null utxoUser && null utxoNetwork) "both = ø"
                & cover 1 (not (null utxoUser) && not (null utxoNetwork)) "none = ø"
  where
    property utxoNetwork utxoUser tx =
        UTxO (utxoUser <> utxoNetwork) === newEvaluateTransactionResponse
            const
            (\_ -> error "evaluation failed unexpectedly")
            (UTxO utxoNetwork)
            (SomeEvaluationInAnyEra @BabbageEra (UTxO utxoUser) tx)

prop_coherent_intersection :: Property
prop_coherent_intersection =
    forAllShrinkBlind genUtxoBabbage shrinkUtxo $ \(UTxO utxoNetwork) ->
    forAllBlind arbitrary $ \tx ->
        property utxoNetwork utxoNetwork tx
  where
    property utxoNetwork utxoUser tx =
        UTxO (utxoUser <> utxoNetwork) === newEvaluateTransactionResponse
            const
            (\_ -> error "evaluation failed unexpectedly")
            (UTxO utxoNetwork)
            (SomeEvaluationInAnyEra @BabbageEra (UTxO utxoUser) tx)

prop_ambiguous_intersection :: Property
prop_ambiguous_intersection =
    forAllBlind (genUtxoBabbage `suchThat` (\(UTxO u) -> not (null u))) $ \(UTxO utxo) ->
    forAllBlind arbitrary $ \tx ->
    forAllBlind arbitrary $ \coinFlip ->
        let (utxoNetwork, utxoUser)
                | coinFlip  = (utxo, mutateTxOut <$> utxo)
                | otherwise = (mutateTxOut <$> utxo, utxo)
         in
            property utxoNetwork utxoUser tx
  where
    mutateTxOut :: TxOut' -> TxOut'
    mutateTxOut (BabbageTxOut addr (MaryValue coins assets) datum script) =
        BabbageTxOut addr (MaryValue (coins <> Coin 1) assets) datum script

    property :: Map TxIn TxOut' -> Map TxIn TxOut' -> Tx' -> Property
    property utxoNetwork utxoUser tx =
        newEvaluateTransactionResponse
            (\_u _tx -> error "evaluation succeeded unexpectedly")
            (\case
                OverlappingAdditionalUtxo keys -> conjoin
                    [ Map.keysSet utxoUser === keys
                    , Map.keysSet utxoNetwork === keys
                    ]
                _ -> error "returned unexpected error"
            )
            (UTxO utxoNetwork)
            (SomeEvaluationInAnyEra (UTxO utxoUser) tx)

prop_babbage_to_dijkstra :: Property
prop_babbage_to_dijkstra =
    forAllShrinkBlind genUtxoBabbage shrinkUtxo $ \utxo ->
        counterexample "not upgraded"
            $ newEvaluateTransactionResponse @DijkstraEra
                (\u tx -> u == upgrade (upgrade utxo) && Right tx == expected)
                (const False)
                mempty
                (SomeEvaluationInAnyEra @BabbageEra utxo (mkBasicTx mkBasicTxBody))
  where
    expected = upgradeTxToConway (mkBasicTx mkBasicTxBody) >>= upgradeTxToDijkstra

spec_phase2_invalid_to_dijkstra :: IO ()
spec_phase2_invalid_to_dijkstra =
    newEvaluateTransactionResponse @DijkstraEra
        (\_ _ -> Nothing)
        Just
        mempty
        (SomeEvaluationInAnyEra @BabbageEra mempty tx)
        `shouldSatisfy` isCannotUpgrade
  where
    tx = mkBasicTx mkBasicTxBody & Alonzo.isPhase2ValidTxL .~ Alonzo.Phase2Invalid

spec_later_era_than_network :: IO ()
spec_later_era_than_network = do
    onBabbage conway `shouldSatisfy` isCannotUpgrade
    onBabbage dijkstra `shouldSatisfy` isCannotUpgrade
    onConway dijkstra `shouldSatisfy` isCannotUpgrade
  where
    conway = SomeEvaluationInAnyEra @ConwayEra mempty (mkBasicTx mkBasicTxBody)
    dijkstra = SomeEvaluationInAnyEra @DijkstraEra mempty (mkBasicTx mkBasicTxBody)
    onBabbage = newEvaluateTransactionResponse @BabbageEra (\_ _ -> Nothing) Just mempty
    onConway = newEvaluateTransactionResponse @ConwayEra (\_ _ -> Nothing) Just mempty

isCannotUpgrade :: Maybe EvaluateTransactionError -> Bool
isCannotUpgrade = \case
    Just CannotUpgradeTransaction{} -> True
    _ -> False

prop_merge_across_eras :: Property
prop_merge_across_eras =
    forAllBlind (arbitrary @(UTxO BabbageEra)) $ \babbage ->
    forAllBlind (arbitrary @(UTxO ConwayEra)) $ \conway ->
    forAllBlind (arbitrary @(UTxO DijkstraEra)) $ \dijkstra ->
        conjoin
            [ dijkstraKeys (mergeUtxo a b) === Just (keys a <> keys b)
            | older <- [UTxOInBabbageEra babbage, UTxOInConwayEra conway]
            , (a, b) <- [(older, UTxOInDijkstraEra dijkstra), (UTxOInDijkstraEra dijkstra, older)]
            ]
  where
    keys :: MultiEraUTxO () -> Set TxIn
    keys = \case
        UTxOInBabbageEra (UTxO u) -> Map.keysSet u
        UTxOInConwayEra (UTxO u) -> Map.keysSet u
        UTxOInDijkstraEra (UTxO u) -> Map.keysSet u

    dijkstraKeys :: MultiEraUTxO () -> Maybe (Set TxIn)
    dijkstraKeys = \case
        UTxOInDijkstraEra (UTxO u) -> Just (Map.keysSet u)
        _ -> Nothing

prop_merge_first_wins_across_eras :: Property
prop_merge_first_wins_across_eras =
    forAllBlind arbitrary $ \txIn ->
    forAllBlind (arbitrary @(BabbageTxOut BabbageEra)) $ \babbageOut ->
    forAllBlind (arbitrary @(BabbageTxOut ConwayEra)) $ \conwayOut ->
    forAllBlind (arbitrary @(BabbageTxOut DijkstraEra)) $ \dijkstraOut ->
        let babbage = UTxOInBabbageEra (UTxO (Map.singleton txIn babbageOut))
            conway = UTxOInConwayEra (UTxO (Map.singleton txIn conwayOut))
            dijkstra = UTxOInDijkstraEra (UTxO (Map.singleton txIn dijkstraOut))
         in conjoin
            [ lookupDijkstra txIn (mergeUtxo babbage dijkstra) === Just (upgrade (upgrade babbageOut))
            , lookupDijkstra txIn (mergeUtxo dijkstra babbage) === Just dijkstraOut
            , lookupDijkstra txIn (mergeUtxo conway dijkstra) === Just (upgrade conwayOut)
            , lookupDijkstra txIn (mergeUtxo dijkstra conway) === Just dijkstraOut
            ]
  where
    lookupDijkstra :: TxIn -> MultiEraUTxO () -> Maybe (BabbageTxOut DijkstraEra)
    lookupDijkstra k = \case
        UTxOInDijkstraEra (UTxO u) -> Map.lookup k u
        _ -> Nothing

prop_mempool_across_eras :: Property
prop_mempool_across_eras =
    forAllBlind (listOf1 (arbitrary @(BabbageTxOut ConwayEra))) $ \conwayOuts ->
    forAllBlind (arbitrary @(BabbageTxOut DijkstraEra)) $ \dijkstraOut ->
        let conwayTx :: Tx TopTx ConwayEra
            conwayTx = mkBasicTx (mkBasicTxBody & outputsTxBodyL .~ fromList conwayOuts)

            spent :: TxIn
            spent = TxIn (txIdTx conwayTx) minBound

            dijkstraTx :: Tx TopTx DijkstraEra
            dijkstraTx = mkBasicTx $ mkBasicTxBody
                & inputsTxBodyL .~ Set.singleton spent
                & outputsTxBodyL .~ fromList [dijkstraOut]

            mempool :: [LocalTxMonitorTx (CardanoBlock StandardCrypto)]
            mempool = [monitoredConway conwayTx, monitoredDijkstra dijkstraTx]

            expected :: Map TxIn (BabbageTxOut DijkstraEra)
            expected = Map.fromList $
                [ (TxIn (txIdTx conwayTx) ix, upgrade out)
                | (ix, out) <- zip [minBound ..] conwayOuts
                , ix /= minBound
                ]
                <> [ (TxIn (txIdTx dijkstraTx) minBound, dijkstraOut) ]
         in case utxoFromMempool mempool of
                UTxOInDijkstraEra (UTxO u) -> u === expected
                _ -> counterexample "expected a Dijkstra UTxO" False

prop_mempool_sub_transactions :: Property
prop_mempool_sub_transactions =
    forAllBlind (vectorOf 3 (arbitrary @(BabbageTxOut DijkstraEra))) $ \earlierOuts ->
    forAllBlind (arbitrary @(BabbageTxOut DijkstraEra)) $ \subOut ->
    forAllBlind (arbitrary @(BabbageTxOut DijkstraEra)) $ \topOut ->
        let earlierTx :: Tx TopTx DijkstraEra
            earlierTx = mkBasicTx (mkBasicTxBody & outputsTxBodyL .~ fromList earlierOuts)

            spentBySubTx, spentByTopTx :: TxIn
            spentBySubTx = TxIn (txIdTx earlierTx) minBound
            spentByTopTx = TxIn (txIdTx earlierTx) (succ minBound)

            subTx :: Tx SubTx DijkstraEra
            subTx = mkBasicTx $ mkBasicTxBody
                & inputsTxBodyL .~ Set.singleton spentBySubTx
                & outputsTxBodyL .~ fromList [subOut]

            topTx :: Tx TopTx DijkstraEra
            topTx = mkBasicTx $ mkBasicTxBody
                & inputsTxBodyL .~ Set.singleton spentByTopTx
                & outputsTxBodyL .~ fromList [topOut]
                & subTransactionsTxBodyL .~ OMap.singleton subTx

            mempool :: [LocalTxMonitorTx (CardanoBlock StandardCrypto)]
            mempool = [monitoredDijkstra earlierTx, monitoredDijkstra topTx]

            expected :: Map TxIn (BabbageTxOut DijkstraEra)
            expected = Map.fromList $
                [ (TxIn (txIdTx earlierTx) ix, out)
                | (ix, out) <- zip [minBound ..] earlierOuts
                , TxIn (txIdTx earlierTx) ix `notElem` [spentBySubTx, spentByTopTx]
                ]
                <> [ (TxIn (txIdTx topTx) minBound, topOut)
                   , (TxIn (txIdTx subTx) minBound, subOut)
                   ]
         in case utxoFromMempool mempool of
                UTxOInDijkstraEra (UTxO u) -> u === expected
                _ -> counterexample "expected a Dijkstra UTxO" False

spec_mempool_snapshots :: IO ()
spec_mempool_snapshots = do
    (ExecutionUnitsEvaluator{readMempoolM}, _, LocalTxMonitorClient start) <-
        newExecutionUnitsEvaluator nullTracer
    let snapshot = do
            LMM.SendMsgAcquire onAcquired <- start
            LMM.SendMsgNextTx onFirstTx <- onAcquired (SlotNo 1)
            LMM.SendMsgNextTx onLastTx <- onFirstTx (Just tx)
            LMM.SendMsgAwaitAcquire onNewSnapshot <- onLastTx Nothing
            pure onNewSnapshot
    withAsync readMempoolM $ \firstRead -> do
        settledStatus firstRead `shouldReturn` ThreadBlocked BlockedOnSTM
        withAsync snapshot $ \firstSnapshot -> do
            settledStatus firstSnapshot `shouldReturn` ThreadFinished
            (length <$> wait firstRead) `shouldReturn` 1
            onNewSnapshot <- wait firstSnapshot
            let nextSnapshot = do
                    LMM.SendMsgNextTx onEmpty <- onNewSnapshot (SlotNo 2)
                    void (onEmpty Nothing)
            withAsync nextSnapshot $ \secondSnapshot ->
                settledStatus secondSnapshot `shouldReturn` ThreadFinished
            (length <$> readMempoolM) `shouldReturn` 0
  where
    -- The status of a thread once it is done, or waits in an STM transaction.
    settledStatus :: Async IO a -> IO ThreadStatus
    settledStatus thread = threadStatus (asyncThreadId thread) >>= \case
        ThreadRunning -> yield >> settledStatus thread
        ThreadBlocked reason | reason /= BlockedOnSTM -> yield >> settledStatus thread
        status -> pure status

    tx :: LocalTxMonitorTx (CardanoBlock StandardCrypto)
    tx = monitoredConway (mkBasicTx mkBasicTxBody)

monitoredConway :: Tx TopTx ConwayEra -> LocalTxMonitorTx (CardanoBlock StandardCrypto)
monitoredConway =
    HardForkLocalTxMonitorTx . OneEraLocalTxMonitorTx
        . S . S . S . S . S . S . Z . ShelleyLocalTxMonitorTx . UnsafeMkMempoolTx

monitoredDijkstra :: Tx TopTx DijkstraEra -> LocalTxMonitorTx (CardanoBlock StandardCrypto)
monitoredDijkstra =
    HardForkLocalTxMonitorTx . OneEraLocalTxMonitorTx
        . S . S . S . S . S . S . S . Z . ShelleyLocalTxMonitorTx
