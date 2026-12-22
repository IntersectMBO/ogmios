--  This Source Code Form is subject to the terms of the Mozilla Public
--  License, v. 2.0. If a copy of the MPL was not distributed with this
--  file, You can obtain one at http://mozilla.org/MPL/2.0/.

module Ogmios.Data.Json.Dijkstra (
    encodeBlock,
    encodeNativeScript,
    encodeScript,
    encodeTx,
    encodeTxOut,
    encodeUtxo,
    encodeDelegCert,
    encodeGenesis,
    encodeTxCert,
    encodeScriptPurposeItem,
    encodeScriptPurposeIndex,
    encodeGovAction,
    encodeProposalProcedure,
    encodeContextError,
    encodePParams,
    encodePParamsUpdate,
    encodePParamsHKD,
) where

import Ogmios.Data.Json.Prelude

import Cardano.Ledger.Address (
    DirectDeposits (..),
 )
import Cardano.Ledger.Alonzo.Plutus.Context (
    ContextError,
 )
import Cardano.Ledger.Api (
    AsItem (..),
    AsIx (..),
    PlutusPurpose,
 )
import Cardano.Ledger.MemoBytes (
    getMemoRawType,
 )
import Cardano.Ledger.Plutus.TxInfo (
    TxOutSource (..),
 )

import Cardano.Ledger.BaseTypes (
    BoundedRational (..),
    Exclusive (..),
    Inclusive (..),
    Milliseconds32 (..),
    NonNegativeInterval,
    PositiveInterval,
    ProtVer,
 )
import Cardano.Ledger.Compactible (
    fromCompact,
 )
import Cardano.Ledger.Conway.PParams (
    THKD (..),
 )
import Cardano.Ledger.HKD (
    HKDFunctor (..),
 )
import Cardano.Slotting.Slot (
    SlotInterval (..),
 )

import qualified Cardano.Ledger.HKD as Ledger

import qualified Cardano.Ledger.Allegra.Scripts as Al
import qualified Cardano.Ledger.Alonzo.Plutus.TxInfo as Al
import qualified Cardano.Ledger.Alonzo.Scripts as Al
import qualified Cardano.Ledger.Api as Ledger
import qualified Cardano.Ledger.Babbage.Core as Ba
import qualified Cardano.Ledger.Babbage.TxBody as Ba
import qualified Cardano.Ledger.Babbage.TxInfo as Ba
import qualified Cardano.Ledger.Binary as Binary
import qualified Cardano.Ledger.Block as Ledger
import qualified Cardano.Ledger.Conway.Governance as Cn
import qualified Cardano.Ledger.Conway.TxInfo as Cn
import qualified Cardano.Ledger.Core as Ledger
import qualified Cardano.Ledger.Credential as Ledger
import qualified Cardano.Ledger.Dijkstra.Genesis as Di
import qualified Cardano.Ledger.Dijkstra.PParams as Di
import qualified Cardano.Ledger.Dijkstra.Scripts as Di
import qualified Cardano.Ledger.Dijkstra.Tx as Di
import qualified Cardano.Ledger.Dijkstra.TxBody as Di
import qualified Cardano.Ledger.Dijkstra.TxCert as Di
import qualified Cardano.Ledger.Dijkstra.TxInfo as Di
import qualified Cardano.Ledger.Mary.Value as Ma
import qualified Cardano.Ledger.Plutus as Ledger
import qualified Cardano.Ledger.Shelley.API as Sh

import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import qualified Cardano.Protocol.Leios.BlockHeader as Leios
import qualified Ogmios.Data.Json.Allegra as Allegra
import qualified Ogmios.Data.Json.Alonzo as Alonzo
import qualified Ogmios.Data.Json.Conway as Conway
import qualified Ogmios.Data.Json.Mary as Mary
import qualified Ogmios.Data.Json.Shelley as Shelley

import Ouroboros.Consensus.Shelley.Ledger.Block (
    ShelleyBlock (..),
 )

encodeBlock ::
    (MetadataFormat, IncludeCbor) ->
    ShelleyBlock (Praos2 StandardCrypto) DijkstraEra ->
    Json
encodeBlock opts (ShelleyBlock (Ledger.Block blkHeader txs) headerHash) =
    encodeObject
        ( "type"
            .= encodeText "praos"
            <> "era"
            .= encodeText "dijkstra"
            <> "id"
            .= Shelley.encodeShelleyHash headerHash
            <> encodeHeader blkHeader
            <> "transactions"
            .= encodeFoldable (encodeTx opts) (txs ^. Ledger.txSeqBlockBodyL)
        )

encodeHeader ::
    Leios.Header StandardCrypto ->
    Series
encodeHeader (Leios.Header hBody _hSig) =
    "size" .=
        encodeSingleton "bytes" (encodeWord32 (Leios.hbBodySize hBody)) <>
    "height" .=
        encodeBlockNo (Leios.hbBlockNo hBody) <>
    "slot" .=
        encodeSlotNo (Leios.hbSlotNo hBody) <>
    "ancestor" .=
        Shelley.encodePrevHash (Leios.hbPrev hBody) <>
    "issuer" .= encodeObject
        ( "verificationKey" .=
            Shelley.encodeVKey (Leios.hbVk hBody) <>
          "vrfVerificationKey" .=
            Shelley.encodeVerKeyVRF (Leios.hbVrfVk hBody) <>
          "operationalCertificate" .=
            Shelley.encodeOCert (Leios.hbOCert hBody) <>
          "leaderValue" .=
            Shelley.encodeCertifiedVRF (Leios.hbVrfRes hBody)
        ) <>
    "protocol" .= encodeObject
        ( "version" .=
            encodeSingleton "major" (encodeWord32 (Ledger.bhviHighestSupportedMajorVersion versionInfo)) <>
          "softwareTag" .=
            encodeWord32 (Ledger.bhviSelfReportedSoftwareTag versionInfo)
        ) <>
    "leios" .= encodeObject
        ( "blockBodyContainsLeiosCert" .=
            encodeBool (Leios.hbBlockBodyContainsLeiosCert hBody) <>
          "ebReferencesAnnouncement" .=?
            OmitWhenNothing encodeEbReferencesAnnouncement (Leios.hbEbReferencesAnnouncement hBody)
        )
  where
    versionInfo = Leios.hbVersionInfo hBody

encodeEbReferencesAnnouncement ::
    Ledger.EbReferencesAnnouncement ->
    Json
encodeEbReferencesAnnouncement x =
    encodeObject
        ( "hash" .=
            Shelley.encodeHash (Ledger.extractHash (Ledger.ebReferencesAnnouncementHash x)) <>
          "size" .=
            encodeSingleton "bytes" (encodeWord32 (Ledger.ebReferencesAnnouncementSize x))
        )

encodeTx ::
    (MetadataFormat, IncludeCbor) ->
    Ledger.Tx Ledger.TopTx DijkstraEra ->
    Json
encodeTx (fmt, opts) tx =
    encodeObject
        ( Shelley.encodeTxId (Ledger.txIdTxBody @DijkstraEra dtBody)
            <> "spends"
            .= Alonzo.encodeIsValid (tx ^. Ledger.isPhase2ValidTxL)
            <> encodeTxBody (fmt, opts) dtBody (strictMaybe mempty (Map.keys . snd) auxiliary)
            <> "metadata"
            .=? OmitWhenNothing fst auxiliary
            <> Alonzo.encodeWitnessSet (encodeScript opts) (snd <$> auxiliary) encodeScriptPurposeIndex (tx ^. Ledger.witsTxL)
            <> if includeTransactionCbor opts
                then
                    "cbor" .= encodeByteStringBase16 (encodeSubmissionCbor tx)
                else
                    mempty
        )
  where
    dtBody = tx ^. Ledger.bodyTxL
    auxiliary =
        encodeAuxiliaryData (fmt, opts) (dtBody ^. Ledger.auxDataHashTxBodyL) (tx ^. Ledger.auxDataTxL)

-- | The transaction as submitted: the ledger's block format appends @is_valid@.
encodeSubmissionCbor ::
    Ledger.Tx Ledger.TopTx DijkstraEra ->
    ByteString
encodeSubmissionCbor tx =
    encodeCbor @DijkstraEra $
        Binary.encodeListLen 3
            <> Binary.encCBOR (tx ^. Ledger.bodyTxL)
            <> Binary.encCBOR (tx ^. Ledger.witsTxL)
            <> Binary.encodeNullStrictMaybe Binary.encCBOR (tx ^. Ledger.auxDataTxL)

encodeSubTx ::
    (MetadataFormat, IncludeCbor) ->
    Di.DijkstraTx Ledger.SubTx DijkstraEra ->
    Json
encodeSubTx (fmt, opts) tx@Di.DijkstraSubTx{Di.dstBody, Di.dstWits, Di.dstAuxData} =
    encodeObject
        ( Shelley.encodeTxId (Ledger.txIdTxBody @DijkstraEra dstBody)
            <> encodeSharedTxBody opts dstBody (strictMaybe mempty (Map.keys . snd) auxiliary)
            <> "metadata"
            .=? OmitWhenNothing fst auxiliary
            <> Alonzo.encodeWitnessSet (encodeScript opts) (snd <$> auxiliary) encodeScriptPurposeIndex dstWits
            <> if includeTransactionCbor opts
                then
                    "cbor" .= encodeByteStringBase16 (encodeCbor @DijkstraEra tx)
                else
                    mempty
        )
  where
    auxiliary =
        encodeAuxiliaryData (fmt, opts) (dstBody ^. Ledger.auxDataHashTxBodyL) dstAuxData

encodeAuxiliaryData ::
    (MetadataFormat, IncludeCbor) ->
    StrictMaybe Ledger.TxAuxDataHash ->
    StrictMaybe (Ledger.TxAuxData DijkstraEra) ->
    StrictMaybe (Json, Alonzo.AuxiliaryScripts DijkstraEra)
encodeAuxiliaryData (fmt, opts) auxDataHash auxData = do
    hash <- Shelley.encodeAuxiliaryDataHash <$> auxDataHash
    (labels, scripts) <- Alonzo.encodeAuxiliaryData (fmt, opts) <$> auxData
    pure
        ( encodeObject ("hash" .= hash <> "labels" .= labels)
        , scripts
        )

-- | Body of a top-level transaction: the fields shared with sub-transactions,
-- followed by those that only top-level transactions have.
encodeTxBody ::
    (MetadataFormat, IncludeCbor) ->
    Ledger.TxBody Ledger.TopTx DijkstraEra ->
    [Ledger.ScriptHash] ->
    Series
encodeTxBody (fmt, opts) x scripts =
    encodeSharedTxBody opts x scripts
        <> "collaterals"
        .=? OmitWhen
            null
            (encodeFoldable (encodeObject . Shelley.encodeTxIn))
            (x ^. Ledger.collateralInputsTxBodyL)
        <> "collateralReturn"
        .=? OmitWhenNothing
            (encodeObject . encodeTxOut opts)
            (x ^. Ledger.collateralReturnTxBodyL)
        <> "totalCollateral"
        .=? OmitWhenNothing
            encodeCoin
            (x ^. Ledger.totalCollateralTxBodyL)
        <> "fee"
        .= encodeCoin (x ^. Ledger.feeTxBodyL)
        <> "startingAccountBalanceIntervals"
        .=? OmitWhen
            (null . Di.unAccountBalanceIntervals)
            encodeAccountBalanceIntervals
            (x ^. Di.startingAccountBalanceIntervalsTxBodyL)
        <> "subTransactions"
        .=? OmitWhen
            null
            (encodeFoldable (encodeSubTx (fmt, opts) . Di.unDijkstraTx))
            (x ^. Di.subTransactionsTxBodyL)

-- | Fields found in both top-level transactions and sub-transactions.
encodeSharedTxBody ::
    IncludeCbor ->
    Ledger.TxBody l DijkstraEra ->
    [Ledger.ScriptHash] ->
    Series
encodeSharedTxBody opts x scripts =
    "inputs"
        .= encodeFoldable (encodeObject . Shelley.encodeTxIn) (x ^. Ledger.inputsTxBodyL)
        <> "references"
        .=? OmitWhen
            null
            (encodeFoldable (encodeObject . Shelley.encodeTxIn))
            (x ^. Ledger.referenceInputsTxBodyL)
        <> "outputs"
        .=? OmitWhen
            null
            (encodeFoldable (encodeObject . encodeTxOut opts))
            (x ^. Ledger.outputsTxBodyL)
        <> "certificates"
        .=? OmitWhen
            null
            (encodeConcatNonEmptyFoldable (fmap encodeObject . encodeTxCert))
            (x ^. Ledger.certsTxBodyL)
        <> "withdrawals"
        .=? OmitWhen
            (null . Ledger.unWithdrawals)
            Shelley.encodeWdrl
            (x ^. Ledger.withdrawalsTxBodyL)
        <> "credits"
        .=? OmitWhen
            (null . unDirectDeposits)
            (encodeMap Shelley.stringifyRewardAcnt encodeCoin . unDirectDeposits)
            (x ^. Di.directDepositsTxBodyL)
        <> "mint"
        .=? OmitWhen
            (== mempty)
            (encodeObject . Mary.encodeMultiAsset)
            (x ^. Ledger.mintTxBodyL)
        <> "requiredExtraSignatories"
        .=? OmitWhen
            null
            (encodeFoldable Shelley.encodeKeyHash)
            guardKeyHashes
        <> "requiredExtraScripts"
        .=? OmitWhen
            null
            (encodeFoldable Shelley.encodeScriptHash)
            scripts
        <> "guards"
        .=? OmitWhen
            null
            (encodeFoldable encodeGuard)
            guards
        <> "topLevelGuards"
        .=? OmitWhen
            null
            (encodeMapAsList encodeTopLevelGuard)
            (x ^. Di.requiredTopLevelGuardsTxBodyL)
        <> "network"
        .=? OmitWhenNothing
            Shelley.encodeNetwork
            (x ^. Ledger.networkIdTxBodyL)
        <> "scriptIntegrityHash"
        .=? OmitWhenNothing
            Alonzo.encodeScriptIntegrityHash
            (x ^. Ledger.scriptIntegrityHashTxBodyL)
        <> "validityInterval"
        .=? OmitWhen
            (\it -> isSNothing (Al.invalidBefore it) && isSNothing (Al.invalidHereafter it))
            Allegra.encodeValidityInterval
            (x ^. Ledger.vldtTxBodyL)
        <> "proposals"
        .=? OmitWhen
            null
            (encodeFoldable (encodeObject . encodeProposalProcedure))
            (x ^. Ledger.proposalProceduresTxBodyL)
        <> "votes"
        .=? OmitWhen
            (null . Cn.unVotingProcedures)
            Conway.encodeVotingProcedures
            (x ^. Ledger.votingProceduresTxBodyL)
        <> "treasury"
        .=? OmitWhen
            (\_ -> isSNothing treasuryValue && treasuryDonation == mempty)
            identity
            ( encodeObject
                ( "value"
                    .=? OmitWhenNothing encodeCoin treasuryValue
                    <> "donation"
                    .=? OmitWhen (== mempty) encodeCoin treasuryDonation
                )
            )
        <> "accountBalanceIntervals"
        .=? OmitWhen
            (null . Di.unAccountBalanceIntervals)
            encodeAccountBalanceIntervals
            (x ^. Di.accountBalanceIntervalsTxBodyL)
  where
    guards =
        x ^. Di.guardsTxBodyL

    guardKeyHashes =
        foldr
            ( \case
                Ledger.KeyHashObj h -> Set.insert h
                Ledger.ScriptHashObj _ -> identity
            )
            mempty
            guards

    treasuryValue =
        x ^. Ledger.currentTreasuryValueTxBodyL

    treasuryDonation =
        x ^. Ledger.treasuryDonationTxBodyL

    -- Guards are listed in the ledger's order, so the index of a guard
    -- redeemer points into the list.
    encodeGuard credential =
        encodeObject ("credential" `Shelley.encodeCredential` credential)

    encodeTopLevelGuard credential datum =
        encodeObject
            ( "credential"
                `Shelley.encodeCredential` credential
                <> "datum"
                .=? OmitWhenNothing (Alonzo.encodeData @DijkstraEra) datum
            )

encodeAccountBalanceIntervals ::
    Di.AccountBalanceIntervals DijkstraEra ->
    Json
encodeAccountBalanceIntervals =
    encodeMapAsList encodeEntry . Di.unAccountBalanceIntervals
  where
    encodeEntry account interval =
        encodeObject
            ( "account"
                .= Shelley.encodeRewardAcnt account
                <> case interval of
                    Di.AccountBalanceLowerBound (Inclusive lo) ->
                        "atLeast" .= encodeCoin lo
                    Di.AccountBalanceUpperBound (Exclusive hi) ->
                        "atMost" .= encodeCoin hi
                    Di.AccountBalanceBothBounds (Inclusive lo) (Exclusive hi) ->
                        "atLeast"
                            .= encodeCoin lo
                            <> "atMost"
                            .= encodeCoin hi
                    Di.AccountBalanceExact coin ->
                        "exactly" .= encodeCoin coin
            )

encodeNativeScript ::
    forall era.
    (Ledger.NativeScript era ~ Di.DijkstraNativeScript era) =>
    Di.DijkstraNativeScript era ->
    Json
encodeNativeScript = encodeObject . go . getMemoRawType
  where
    go = \case
        Di.DijkstraRequireSignature sig ->
            "clause"
                .= encodeText "signature"
                <> "from"
                .= Shelley.encodeKeyHash sig
        Di.DijkstraRequireAllOf xs ->
            "clause"
                .= encodeText "all"
                <> "from"
                .= encodeFoldable encodeNativeScript xs
        Di.DijkstraRequireAnyOf xs ->
            "clause"
                .= encodeText "any"
                <> "from"
                .= encodeFoldable encodeNativeScript xs
        Di.DijkstraRequireMOf n xs ->
            "clause"
                .= encodeText "some"
                <> "atLeast"
                .= encodeInteger (toInteger n)
                <> "from"
                .= encodeFoldable encodeNativeScript xs
        Di.DijkstraTimeStart s ->
            "clause"
                .= encodeText "after"
                <> "slot"
                .= encodeSlotNo s
        Di.DijkstraTimeExpire s ->
            "clause"
                .= encodeText "before"
                <> "slot"
                .= encodeSlotNo s
        Di.DijkstraRequireGuard cred ->
            "clause"
                .= encodeText "guard"
                <> "from"
                .= Shelley.encodeCredentialRaw cred
                <> "origin"
                .= Shelley.encodeCredentialOrigin cred

encodeScript ::
    forall era.
    ( Al.AlonzoEraScript era
    , Ledger.NativeScript era ~ Di.DijkstraNativeScript era
    ) =>
    IncludeCbor ->
    Al.AlonzoScript era ->
    Json
encodeScript opts =
    encodeObject . \case
        Al.NativeScript nativeScript ->
            "language"
                .= encodeText "native"
                <> "json"
                .= encodeNativeScript nativeScript
                <> if includeScriptCbor opts
                    then
                        "cbor"
                            .= encodeByteStringBase16 (Ledger.originalBytes nativeScript)
                    else
                        mempty
        Al.PlutusScript script ->
            "language"
                .= encodeText (Alonzo.stringifyLanguage (Al.plutusScriptLanguage script))
                <> "cbor"
                .= encodeByteStringBase16 (Ledger.originalBytes (Al.plutusScriptBinary script))

encodeTxOut ::
    forall era.
    ( Ledger.Script era ~ Al.AlonzoScript era
    , Ledger.Value era ~ Ma.MaryValue
    , Al.AlonzoEraScript era
    , Ledger.NativeScript era ~ Di.DijkstraNativeScript era
    ) =>
    IncludeCbor ->
    Ba.BabbageTxOut era ->
    Series
encodeTxOut opts (Ba.BabbageTxOut addr value datum script) =
    "address"
        .= Shelley.encodeAddress addr
        <> "value"
        .= Mary.encodeValue value
        <> ( case datum of
                Ledger.NoDatum ->
                    mempty
                Ledger.DatumHash h ->
                    "datumHash" .= Alonzo.encodeDataHash h
                Ledger.Datum bin ->
                    "datum" .= Alonzo.encodeBinaryData bin
           )
        <> "script"
        .=? OmitWhenNothing
            (encodeScript opts)
            script

encodeUtxo ::
    forall era.
    ( Di.DijkstraEraScript era
    , Ledger.Script era ~ Al.AlonzoScript era
    , Ledger.Value era ~ Ma.MaryValue
    , Ledger.TxOut era ~ Ba.BabbageTxOut era
    , Ledger.NativeScript era ~ Di.DijkstraNativeScript era
    ) =>
    Sh.UTxO era ->
    Json
encodeUtxo =
    encodeList id
        . Map.foldrWithKey (\i o -> (:) (encodeIO i o)) []
        . Sh.unUTxO
  where
    encodeIO i o = encodeObject (Shelley.encodeTxIn i <> encodeTxOut includeAllCbor o)

encodeDelegCert ::
    Di.DijkstraDelegCert ->
    NonEmpty Series
encodeDelegCert = \case
    Di.DijkstraRegCert credential deposit ->
        ( "type"
            .= encodeText "stakeCredentialRegistration"
            <> "credential"
            `Shelley.encodeCredential` credential
            <> "deposit"
            .= encodeCoin deposit
        )
            :| []
    Di.DijkstraUnRegCert credential deposit ->
        ( "type"
            .= encodeText "stakeCredentialDeregistration"
            <> "credential"
            `Shelley.encodeCredential` credential
            <> "deposit"
            .= encodeCoin deposit
        )
            :| []
    Di.DijkstraDelegCert credential delegatee ->
        ( "type"
            .= encodeText "stakeDelegation"
            <> "credential"
            `Shelley.encodeCredential` credential
            <> Conway.encodeDelegatee delegatee
        )
            :| []
    Di.DijkstraRegDelegCert credential delegatee deposit ->
        ( "type"
            .= encodeText "stakeCredentialRegistration"
            <> "credential"
            `Shelley.encodeCredential` credential
            <> "deposit"
            .= encodeCoin deposit
        )
            :| [ "type"
                    .= encodeText "stakeDelegation"
                    <> "credential"
                    `Shelley.encodeCredential` credential
                    <> Conway.encodeDelegatee delegatee
               ]

encodeTxCert ::
    Di.DijkstraTxCert era ->
    NonEmpty Series
encodeTxCert = \case
    Di.DijkstraTxCertDeleg dCert ->
        encodeDelegCert dCert
    Di.DijkstraTxCertPool pCert ->
        Shelley.encodePoolCert pCert :| []
    Di.DijkstraTxCertGov cCert ->
        Conway.encodeConwayGovCert cCert :| []

encodeScriptPurposeItem ::
    forall era.
    ( Ledger.TxCert era ~ Di.DijkstraTxCert era
    , Ledger.PParamsHKD StrictMaybe era ~ Di.DijkstraPParams StrictMaybe era
    ) =>
    Di.DijkstraPlutusPurpose AsItem era ->
    Json
encodeScriptPurposeItem =
    encodeObject . \case
        Di.DijkstraSpending (AsItem txIn) ->
            "purpose"
                .= encodeText "spend"
                <> "outputReference"
                .= encodeObject (Shelley.encodeTxIn txIn)
        Di.DijkstraMinting (AsItem policyId) ->
            "purpose"
                .= encodeText "mint"
                <> "policy"
                .= Mary.encodePolicyId policyId
        Di.DijkstraWithdrawing (AsItem acct) ->
            "purpose"
                .= encodeText "withdraw"
                <> "rewardAccount"
                .= Shelley.encodeRewardAcnt acct
        Di.DijkstraVoting (AsItem voter) ->
            "purpose"
                .= encodeText "vote"
                <> "issuer"
                .= Conway.encodeVoter voter
        Di.DijkstraProposing (AsItem proposal) ->
            "purpose"
                .= encodeText "propose"
                <> "proposal"
                .= encodeObject
                    ( "deposit"
                        .= encodeCoin (Cn.pProcDeposit proposal)
                        <> "returnAccount"
                        .= Shelley.encodeRewardAcnt (Cn.pProcReturnAddr proposal)
                        <> "metadata"
                        .= Conway.encodeAnchor (Cn.pProcAnchor proposal)
                        <> "action"
                        .= encodeGovAction (Cn.pProcGovAction proposal)
                    )
        Di.DijkstraCertifying (AsItem cert) ->
            case encodeTxCert cert of
                -- Delegation certificate or credential de-registration certificate
                c :| [] ->
                    "purpose"
                        .= encodeText "publish"
                        <> "certificate"
                        .= encodeObject c
                -- Combination of credential registration & delegation certificate.
                --
                -- Registering credentials is not _scriptable_, so never associated
                -- with a purpose.
                _ :| (c : _) ->
                    "purpose"
                        .= encodeText "publish"
                        <> "certificate"
                        .= encodeObject c
        Di.DijkstraGuarding (AsItem scriptHash) ->
            "purpose"
                .= encodeText "guard"
                <> "script"
                .= Shelley.encodeScriptHash scriptHash

encodeScriptPurposeIndex ::
    forall era.
    () =>
    Di.DijkstraPlutusPurpose AsIx era ->
    Json
encodeScriptPurposeIndex = \case
    Di.DijkstraSpending ix ->
        translate (Al.AlonzoSpending ix)
    Di.DijkstraMinting ix ->
        translate (Al.AlonzoMinting ix)
    Di.DijkstraCertifying (AsIx (AsIx -> ix)) ->
        translate (Al.AlonzoCertifying ix)
    Di.DijkstraWithdrawing ix ->
        translate (Al.AlonzoWithdrawing ix)
    Di.DijkstraVoting (AsIx ix) ->
        encodeObject
            ( "index"
                .= encodeWord32 ix
                <> "purpose"
                .= encodeText "vote"
            )
    Di.DijkstraProposing (AsIx ix) ->
        encodeObject
            ( "index"
                .= encodeWord32 ix
                <> "purpose"
                .= encodeText "propose"
            )
    Di.DijkstraGuarding (AsIx ix) ->
        encodeObject
            ( "index"
                .= encodeWord32 ix
                <> "purpose"
                .= encodeText "guard"
            )
  where
    translate = Alonzo.encodeScriptPurposeIndex @AlonzoEra

encodePParams ::
    (Ledger.PParamsHKD Identity era ~ Di.DijkstraPParams Identity era) =>
    Ledger.PParams era ->
    Json
encodePParams (Ledger.PParams x) =
    encodePParamsHKD (\k encode v -> k .= encode v) identity x

encodePParamsUpdate ::
    (Ledger.PParamsHKD StrictMaybe era ~ Di.DijkstraPParams StrictMaybe era) =>
    Ledger.PParamsUpdate era ->
    Json
encodePParamsUpdate (Ledger.PParamsUpdate x) =
    encodePParamsHKD (\k encode v -> k .=? OmitWhenNothing encode v) (const SNothing) x

encodePParamsHKD ::
    forall f era.
    (HKDFunctor f) =>
    (forall a. Text -> (a -> Json) -> Ledger.HKD f a -> Series) ->
    (forall a. a -> Ledger.HKD f a) ->
    Di.DijkstraPParams f era ->
    Json
encodePParamsHKD encode pure_ x =
    encode
        "minFeeCoefficient"
        (encodeInteger . unCoin . fromCompact . Ba.unCoinPerByte)
        (unTHKD (Di.dppTxFeePerByte x))
        <> encode
            "minFeeConstant"
            (encodeCoin . fromCompact)
            (unTHKD (Di.dppTxFeeFixed x))
        <> "minFeeReferenceScripts"
        .=? OmitWhen
            (== encodeObject mempty)
            identity
            ( encodeObject
                ( encode
                    "base"
                    ( \(base :: NonNegativeInterval) ->
                        encodeDouble (fromRational (unboundRational base))
                    )
                    (unTHKD (Di.dppMinFeeRefScriptCostPerByte x))
                    <> encode
                        "range"
                        (encodeNonZero encodeWord32)
                        (unTHKD (Di.dppRefScriptCostStride x))
                    <> encode
                        "multiplier"
                        ( \(multiplier :: PositiveInterval) ->
                            encodeDouble (fromRational (unboundRational multiplier))
                        )
                        (unTHKD (Di.dppRefScriptCostMultiplier x))
                )
            )
        <> encode
            "maxBlockBodySize"
            (encodeSingleton "bytes" . encodeWord32)
            (unTHKD (Di.dppMaxBBSize x))
        <> encode
            "maxBlockHeaderSize"
            (encodeSingleton "bytes" . encodeWord16)
            (unTHKD (Di.dppMaxBHSize x))
        <> encode
            "maxTransactionSize"
            (encodeSingleton "bytes" . encodeWord32)
            (unTHKD (Di.dppMaxTxSize x))
        <> encode
            "stakeCredentialDeposit"
            (encodeCoin . fromCompact)
            (unTHKD (Di.dppKeyDeposit x))
        <> encode
            "stakePoolDeposit"
            (encodeCoin . fromCompact)
            (unTHKD (Di.dppPoolDeposit x))
        <> encode
            "stakePoolRetirementEpochBound"
            encodeEpochInterval
            (unTHKD (Di.dppEMax x))
        <> encode
            "desiredNumberOfStakePools"
            encodeWord16
            (unTHKD (Di.dppNOpt x))
        <> encode
            "stakePoolPledgeInfluence"
            encodeNonNegativeInterval
            (unTHKD (Di.dppA0 x))
        <> encode
            "monetaryExpansion"
            encodeUnitInterval
            (unTHKD (Di.dppRho x))
        <> encode
            "treasuryExpansion"
            encodeUnitInterval
            (unTHKD (Di.dppTau x))
        <> encode
            "minStakePoolCost"
            (encodeCoin . fromCompact)
            (unTHKD (Di.dppMinPoolCost x))
        <> encode
            "minUtxoDepositConstant"
            encodeCoin
            (pure_ (Coin 0))
        <> encode
            "minUtxoDepositCoefficient"
            (encodeInteger . unCoin . fromCompact . Ba.unCoinPerByte)
            (unTHKD (Di.dppCoinsPerUTxOByte x))
        <> encode
            "plutusCostModels"
            Alonzo.encodeCostModels
            (unTHKD (Di.dppCostModels x))
        <> encode
            "scriptExecutionPrices"
            Alonzo.encodePrices
            (unTHKD (Di.dppPrices x))
        <> encode
            "maxExecutionUnitsPerTransaction"
            (Alonzo.encodeExUnits . Al.unOrdExUnits)
            (unTHKD (Di.dppMaxTxExUnits x))
        <> encode
            "maxExecutionUnitsPerBlock"
            (Alonzo.encodeExUnits . Al.unOrdExUnits)
            (unTHKD (Di.dppMaxBlockExUnits x))
        <> encode
            "maxValueSize"
            (encodeSingleton "bytes" . encodeWord32)
            (unTHKD (Di.dppMaxValSize x))
        <> encode
            "collateralPercentage"
            encodeWord16
            (unTHKD (Di.dppCollateralPercentage x))
        <> encode
            "maxCollateralInputs"
            encodeWord16
            (unTHKD (Di.dppMaxCollateralInputs x))
        <> encode
            "version"
            Shelley.encodeProtVer
            (fromNoUpdate @f @ProtVer (Di.dppProtocolVersion x))
        <> encode
            "stakePoolVotingThresholds"
            Conway.encodePoolVotingThresholds
            (unTHKD (Di.dppPoolVotingThresholds x))
        <> encode
            "delegateRepresentativeVotingThresholds"
            Conway.encodeDRepVotingThresholds
            (unTHKD (Di.dppDRepVotingThresholds x))
        <> encode
            "constitutionalCommitteeMinSize"
            encodeWord16
            (unTHKD (Di.dppCommitteeMinSize x))
        <> encode
            "constitutionalCommitteeMaxTermLength"
            encodeEpochInterval
            (unTHKD (Di.dppCommitteeMaxTermLength x))
        <> encode
            "governanceActionLifetime"
            encodeEpochInterval
            (unTHKD (Di.dppGovActionLifetime x))
        <> encode
            "governanceActionDeposit"
            (encodeCoin . fromCompact)
            (unTHKD (Di.dppGovActionDeposit x))
        <> encode
            "delegateRepresentativeDeposit"
            (encodeCoin . fromCompact)
            (unTHKD (Di.dppDRepDeposit x))
        <> encode
            "delegateRepresentativeMaxIdleTime"
            encodeEpochInterval
            (unTHKD (Di.dppDRepActivity x))
        <> encode
            "maxReferenceScriptsSizePerBlock"
            (encodeSingleton "bytes" . encodeWord32)
            (unTHKD (Di.dppMaxRefScriptSizePerBlock x))
        <> encode
            "maxReferenceScriptsSizePerTransaction"
            (encodeSingleton "bytes" . encodeWord32)
            (unTHKD (Di.dppMaxRefScriptSizePerTx x))
        <> encode
            "maxStakePoolPledgeLeverage"
            (encodeStrictMaybe encodeNonNegativeInterval . Ledger.unMaxPledgeLeverage)
            (unTHKD (Di.dppMaxPledgeLeverage x))
        <> encode
            "minStakePoolMargin"
            encodeUnitInterval
            (unTHKD (Di.dppMinPoolMargin x))
        <> encode
            "leiosAnnouncementPeriodLength"
            (encodeSingleton "milliseconds" . encodeWord32 . unMilliseconds32)
            (unTHKD (Di.dppLeiosAnnouncementPeriodLength x))
        <> encode
            "leiosVotePeriodLength"
            (encodeSingleton "milliseconds" . encodeWord32 . unMilliseconds32)
            (unTHKD (Di.dppLeiosVotePeriodLength x))
        <> encode
            "leiosDiffusionPeriodLength"
            (encodeSingleton "milliseconds" . encodeWord32 . unMilliseconds32)
            (unTHKD (Di.dppLeiosDiffusionPeriodLength x))
        <> encode
            "leiosCommitteeSize"
            encodeWord16
            (unTHKD (Di.dppLeiosCommitteeSize x))
        <> encode
            "leiosQuorumStakeThreshold"
            encodeUnitInterval
            (unTHKD (Di.dppLeiosQuorumStakeThreshold x))
        <> encode
            "maxEndorserBlockReferencesSize"
            (encodeSingleton "bytes" . encodeWord32)
            (unTHKD (Di.dppMaxEndorserBlockReferencesSize x))
        <> encode
            "maxEndorserBlockTransactionsSize"
            (encodeSingleton "bytes" . encodeWord32)
            (unTHKD (Di.dppMaxEndorserBlockTxsSize x))
        <> encode
            "maxExecutionUnitsPerEndorserBlock"
            (Alonzo.encodeExUnits . Al.unOrdExUnits)
            (unTHKD (Di.dppMaxEndorserBlockExUnits x))
        <> encode
            "maxReferenceScriptsSizePerEndorserBlock"
            (encodeSingleton "bytes" . encodeWord32)
            (unTHKD (Di.dppMaxRefScriptSizePerEndorserBlock x))
        <> encode
            "perasMinCandidateBlockAge"
            (encodeWord32 . unSlotInterval)
            (unTHKD (Di.dppPerasMinCandidateBlockAge x))
        <> encode
            "perasHealingFactor"
            ( \(factor :: PositiveInterval) ->
                encodeRational (unboundRational factor)
            )
            (unTHKD (Di.dppPerasHealingFactor x))
        <> encode
            "perasCertificateBoost"
            encodeWord16
            (unTHKD (Di.dppPerasCertBoost x))
        <> encode
            "perasTargetCommitteeSize"
            encodeWord16
            (unTHKD (Di.dppPerasTargetCommitteeSize x))
        <> encode
            "perasBootstrapRound"
            (encodeStrictMaybe encodeWord32)
            (unTHKD (Di.dppPerasBootstrapRound x))
        <> encode
            "perasQuorumThresholdSafetyMargin"
            encodeUnitInterval
            (unTHKD (Di.dppPerasQuorumThresholdSafetyMargin x))
        <> encode
            "referenceInputsCostPerMultiAssetByte"
            (encodeInteger . unCoin . fromCompact . Ba.unCoinPerByte)
            (unTHKD (Di.dppRefInputsCostPerMultiAssetByte x))
        <> encode
            "referenceInputsCostPerDatumByte"
            (encodeInteger . unCoin . fromCompact . Ba.unCoinPerByte)
            (unTHKD (Di.dppRefInputsCostPerDatumByte x))
        & encodeObject

encodeGenesis ::
    Di.DijkstraGenesis ->
    Json
encodeGenesis genesis =
    encodeObject
        ( "era"
            .= encodeText "dijkstra"
            <> "updatableParameters"
            .= encodeObject
                ( "minFeeReferenceScripts"
                    .= encodeObject
                        ( "range"
                            .= encodeNonZero encodeWord32 (Di.udppRefScriptCostStride x)
                            <> "multiplier"
                            .= encodeDouble (fromRational (unboundRational (Di.udppRefScriptCostMultiplier x)))
                        )
                    <> "maxReferenceScriptsSizePerBlock"
                    .= encodeSingleton "bytes" (encodeWord32 (Di.udppMaxRefScriptSizePerBlock x))
                    <> "maxReferenceScriptsSizePerTransaction"
                    .= encodeSingleton "bytes" (encodeWord32 (Di.udppMaxRefScriptSizePerTx x))
                    <> "maxStakePoolPledgeLeverage"
                    .= encodeStrictMaybe encodeNonNegativeInterval (Ledger.unMaxPledgeLeverage (Di.udppMaxPledgeLeverage x))
                    <> "minStakePoolMargin"
                    .= encodeUnitInterval (Di.udppMinPoolMargin x)
                    <> "plutusCostModels"
                    .= Alonzo.encodeCostModels (Ledger.mkCostModels (Map.singleton Ledger.PlutusV4 (Di.udppPlutusV4CostModel x)))
                    <> "leiosAnnouncementPeriodLength"
                    .= encodeSingleton "milliseconds" (encodeWord32 (unMilliseconds32 (Di.udppLeiosAnnouncementPeriodLength x)))
                    <> "leiosVotePeriodLength"
                    .= encodeSingleton "milliseconds" (encodeWord32 (unMilliseconds32 (Di.udppLeiosVotePeriodLength x)))
                    <> "leiosDiffusionPeriodLength"
                    .= encodeSingleton "milliseconds" (encodeWord32 (unMilliseconds32 (Di.udppLeiosDiffusionPeriodLength x)))
                    <> "leiosCommitteeSize"
                    .= encodeWord16 (Di.udppLeiosCommitteeSize x)
                    <> "leiosQuorumStakeThreshold"
                    .= encodeUnitInterval (Di.udppLeiosQuorumStakeThreshold x)
                    <> "maxEndorserBlockReferencesSize"
                    .= encodeSingleton "bytes" (encodeWord32 (Di.udppMaxEndorserBlockReferencesSize x))
                    <> "maxEndorserBlockTransactionsSize"
                    .= encodeSingleton "bytes" (encodeWord32 (Di.udppMaxEndorserBlockTxsSize x))
                    <> "maxExecutionUnitsPerEndorserBlock"
                    .= Alonzo.encodeExUnits (Al.unOrdExUnits (Di.udppMaxEndorserBlockExUnits x))
                    <> "maxReferenceScriptsSizePerEndorserBlock"
                    .= encodeSingleton "bytes" (encodeWord32 (Di.udppMaxRefScriptSizePerEndorserBlock x))
                    <> "perasMinCandidateBlockAge"
                    .= encodeWord32 (unSlotInterval (Di.udppPerasMinCandidateBlockAge x))
                    <> "perasHealingFactor"
                    .= encodeRational (unboundRational (Di.udppPerasHealingFactor x))
                    <> "perasCertificateBoost"
                    .= encodeWord16 (Di.udppPerasCertBoost x)
                    <> "perasTargetCommitteeSize"
                    .= encodeWord16 (Di.udppPerasTargetCommitteeSize x)
                    <> "perasBootstrapRound"
                    .= encodeStrictMaybe encodeWord32 (Di.udppPerasBootstrapRound x)
                    <> "perasQuorumThresholdSafetyMargin"
                    .= encodeUnitInterval (Di.udppPerasQuorumThresholdSafetyMargin x)
                    <> "referenceInputsCostPerMultiAssetByte"
                    .= (encodeInteger . unCoin . fromCompact . Ba.unCoinPerByte) (Di.udppRefInputsCostPerMultiAssetByte x)
                    <> "referenceInputsCostPerDatumByte"
                    .= (encodeInteger . unCoin . fromCompact . Ba.unCoinPerByte) (Di.udppRefInputsCostPerDatumByte x)
                )
        )
  where
    x = Di.dgUpgradePParams genesis

encodeProposalProcedure ::
    Cn.ProposalProcedure DijkstraEra ->
    Series
encodeProposalProcedure x =
    "deposit"
        .= encodeCoin (Cn.pProcDeposit x)
        <> "returnAccount"
        .= Shelley.encodeRewardAcnt (Cn.pProcReturnAddr x)
        <> "metadata"
        .= Conway.encodeAnchor (Cn.pProcAnchor x)
        <> "action"
        .= encodeGovAction (Cn.pProcGovAction x)

encodeGovAction ::
    forall era.
    (Ledger.PParamsHKD StrictMaybe era ~ Di.DijkstraPParams StrictMaybe era) =>
    Cn.GovAction era ->
    Json
encodeGovAction = \case
    Cn.ParameterChange ancestor pparamsUpdate guardrails ->
        encodeObject
            ( "type"
                .= encodeText "protocolParametersUpdate"
                <> "ancestor"
                .=? OmitWhenNothing
                    (Conway.encodeGovActionId . Cn.unGovPurposeId)
                    ancestor
                <> "parameters"
                .= encodePParamsUpdate pparamsUpdate
                <> "guardrails"
                .= encodeStrictMaybe (\s -> encodeObject ("hash" .= Shelley.encodeScriptHash s)) guardrails
            )
    Cn.HardForkInitiation ancestor version ->
        encodeObject
            ( "type"
                .= encodeText "hardForkInitiation"
                <> "ancestor"
                .=? OmitWhenNothing
                    (Conway.encodeGovActionId . Cn.unGovPurposeId)
                    ancestor
                <> "version"
                .= Shelley.encodeProtVer version
            )
    Cn.TreasuryWithdrawals withdrawals guardrails ->
        encodeObject
            ( "type"
                .= encodeText "treasuryWithdrawals"
                <> "withdrawals"
                .= encodeMap Shelley.stringifyRewardAcnt encodeCoin withdrawals
                <> "guardrails"
                .= encodeStrictMaybe (\s -> encodeObject ("hash" .= Shelley.encodeScriptHash s)) guardrails
            )
    Cn.UpdateCommittee ancestor removed added quorum ->
        encodeObject
            ( "type"
                .= encodeText "constitutionalCommittee"
                <> "ancestor"
                .=? OmitWhenNothing
                    (Conway.encodeGovActionId . Cn.unGovPurposeId)
                    ancestor
                <> "members"
                .= encodeObject
                    ( "added"
                        .= encodeMapAsList (\k -> Conway.encodeConstitutionalCommitteeMember k . SJust) added
                        <> "removed"
                        .= encodeFoldable (`Conway.encodeConstitutionalCommitteeMember` SNothing) removed
                    )
                <> "quorum"
                .= encodeUnitInterval quorum
            )
    Cn.NewConstitution ancestor constitution ->
        encodeObject
            ( "type"
                .= encodeText "constitution"
                <> "ancestor"
                .=? OmitWhenNothing
                    (Conway.encodeGovActionId . Cn.unGovPurposeId)
                    ancestor
                <> Conway.encodeConstitution constitution
            )
    Cn.NoConfidence ancestor ->
        encodeObject
            ( "type"
                .= encodeText "noConfidence"
                <> "ancestor"
                .=? OmitWhenNothing
                    (Conway.encodeGovActionId . Cn.unGovPurposeId)
                    ancestor
            )
    Cn.InfoAction ->
        encodeObject
            ( "type"
                .= encodeText "information"
            )

encodeContextError ::
    ( PlutusPurpose AsIx era ~ Di.DijkstraPlutusPurpose AsIx era
    , ContextError era ~ Di.DijkstraContextError era
    , ToJSON (Cn.ConwayContextError era)
    ) =>
    Di.DijkstraContextError era ->
    Json
encodeContextError =
    encodeText . stringifyContextError

stringifyContextError ::
    ( PlutusPurpose AsIx era ~ Di.DijkstraPlutusPurpose AsIx era
    , ContextError era ~ Di.DijkstraContextError era
    , ToJSON (Cn.ConwayContextError era)
    ) =>
    Di.DijkstraContextError era ->
    Text
stringifyContextError err = case err of
    Di.PointerPresentInOutput TxOutFromInput{} ->
        "Found inputs locked by a (legacy) pointer address. Pointer addresses are no longer supported as of Dijkstra."
    Di.PointerPresentInOutput TxOutFromOutput{} ->
        "Found outputs to a (legacy) pointer address. Pointer addresses are no longer supported as of Dijkstra."
    Di.ConwayContextError (Cn.CurrentTreasuryFieldNotSupported{}) ->
        "Unsupported field in transaction: 'treasury'. Use plutus:v3 or higher, or remove this field."
    Di.ConwayContextError (Cn.VotingProceduresFieldNotSupported{}) ->
        "Unsupported field in transaction: 'votes'. Use plutus:v3 or higher, or remove this field."
    Di.ConwayContextError (Cn.ProposalProceduresFieldNotSupported{}) ->
        "Unsupported field in transaction: 'proposals'. Use plutus:v3 or higher, or remove this field."
    Di.ConwayContextError (Cn.TreasuryDonationFieldNotSupported{}) ->
        "Unsupported field in transaction: 'donation'. Use plutus:v3 or higher, or remove this field."
    Di.ConwayContextError (Cn.ReferenceInputsNotDisjointFromInputs{}) ->
        "Reference inputs must not overlap with regular spending inputs. Move duplicates out of one of the two sets."
    Di.ConwayContextError (Cn.BabbageContextError (Ba.ByronTxOutInContext TxOutFromInput{})) ->
        "Found inputs locked by a (legacy) Byron/Bootstrap address. Don't use those."
    Di.ConwayContextError (Cn.BabbageContextError (Ba.ByronTxOutInContext TxOutFromOutput{})) ->
        "Found outputs to a (legacy) Byron/Bootstrap address. Don't use those."
    Di.ConwayContextError (Cn.BabbageContextError (Ba.InlineDatumsNotSupported{})) ->
        "Inline datums not supported in plutus:v1. Use plutus:v2 or higher."
    Di.ConwayContextError (Cn.BabbageContextError (Ba.ReferenceScriptsNotSupported{})) ->
        "Reference scripts not supported in plutus:v1. Use plutus:v2 or higher."
    Di.ConwayContextError (Cn.BabbageContextError (Ba.ReferenceInputsNotSupported{})) ->
        "Reference inputs not supported in plutus:v1. Use plutus:v2 or higher."
    Di.ConwayContextError (Cn.BabbageContextError (Ba.RedeemerPointerPointsToNothing purpose)) ->
        let (title, ptr) = describePurpose purpose
         in "Couldn't find corresponding redeemer for " <> title <> " #" <> show ptr <> ". Verify your transaction's construction."
    Di.ConwayContextError (Cn.BabbageContextError (Ba.AlonzoContextError (Al.TimeTranslationPastHorizon e))) ->
        "Uncomputable slot arithmetic; transaction's validity bounds go beyond the foreseeable end of the current era: " <> e
    Di.ConwayContextError (Cn.BabbageContextError (Ba.AlonzoContextError (Al.TranslationLogicMissingInput i))) ->
        "Unknown transaction input (missing from UTxO set): " <> Shelley.stringifyTxIn i
    Di.ConwayContextError (Cn.BabbageContextError (Ba.AlonzoContextError (Al.CertificateNotSupported{}))) ->
        "A certificate in the transaction isn't supported in neither plutus:v1 nor plutus:v2. Use plutus:v3 or higher."
    Di.ConwayContextError (Cn.BabbageContextError (Ba.AlonzoContextError (Al.PlutusPurposeNotSupported{}))) ->
        "A script purpose in the transaction isn't supported in neither plutus:v1 nor plutus:v2. Use plutus:v3 or higher."
    Di.ConwayContextError (Cn.BabbageContextError (Ba.AlonzoContextError (Al.ImpossibleContextError e))) ->
        "Unexpected failure while building the script context: " <> e
    Di.ConwayContextError e ->
        Conway.stringifyUnsupportedContextError e
    Di.SubTxContextError txId e ->
        "Failed to build the script context of a sub-transaction (id: " <> Shelley.stringifyTxId txId <> "): " <> stringifyContextError e
    Di.UnsupportedScriptInSubTx lang txId ->
        "Unsupported script language " <> Alonzo.stringifyLanguage lang <> " in sub-transaction (id: " <> Shelley.stringifyTxId txId <> "). Use plutus:v4 or higher in sub-transactions."
    Di.DirectDepositsNotSupported{} ->
        "Direct deposits aren't supported in plutus:v1, plutus:v2 nor plutus:v3. Use plutus:v4 or higher, or remove them."
    Di.AccountBalanceIntervalsNotSupported{} ->
        "Account balance intervals aren't supported in plutus:v1, plutus:v2 nor plutus:v3. Use plutus:v4 or higher, or remove them."
    Di.StartingAccountBalanceIntervalsNotSupported{} ->
        "Starting account balance intervals aren't supported in plutus:v1, plutus:v2 nor plutus:v3. Use plutus:v4 or higher, or remove them."
    Di.GuardScriptHashesNotSupported{} ->
        "Script hashes in guards aren't supported in plutus:v1, plutus:v2 nor plutus:v3. Use plutus:v4 or higher."
    Di.RequiredTopLevelGuardsNotSupported{} ->
        "Required top-level guards aren't supported in plutus:v1, plutus:v2 nor plutus:v3. Use plutus:v4 or higher, or remove them."
    Di.ScriptHashNotFoundForPurpose purpose ->
        let (title, ptr) = describePurpose purpose
         in "Couldn't find the script executed for " <> title <> " #" <> show ptr <> ". Verify your transaction's construction."
  where
    describePurpose :: Di.DijkstraPlutusPurpose AsIx era -> (Text, Word32)
    describePurpose = \case
        Di.DijkstraSpending (AsIx ix) -> ("spending input", ix)
        Di.DijkstraMinting (AsIx ix) -> ("minting policy", ix)
        Di.DijkstraCertifying (AsIx ix) -> ("publishing certificate", ix)
        Di.DijkstraWithdrawing (AsIx ix) -> ("withdrawing from account", ix)
        Di.DijkstraVoting (AsIx ix) -> ("voting as voter", ix)
        Di.DijkstraProposing (AsIx ix) -> ("proposing governance proposal", ix)
        Di.DijkstraGuarding (AsIx ix) -> ("guarding script", ix)
