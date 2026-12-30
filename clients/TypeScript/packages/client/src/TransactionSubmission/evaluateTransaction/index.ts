import {
  InteractionContext,
  Method
} from '../../Connection'
import {
  Ogmios,
  EvaluateTransactionSuccess,
  ExecutionUnits,
  RedeemerPointer,
  SubTransactionReference,
  Utxo
} from '@cardano-ogmios/schema'

export * as errors from './errors'

type Request = Ogmios['EvaluateTransaction']
type Response = Ogmios['EvaluateTransactionResponse']
type Success = EvaluateTransactionSuccess

/**
 * The budget of one script. An evaluation returns a list of these, one per redeemer.
 *
 * `validator` holds the redeemer's purpose (spend | mint | publish | withdraw | vote | propose | guard) and its 0-based index.
 * It is unique only within one transaction level, so match results by `subTransaction.index` and `validator` together.
 *
 * @category TransactionSubmission
 */
export type EvaluationResult = {
  validator: RedeemerPointer;
  /** Absent for scripts of the top-level transaction. */
  subTransaction?: SubTransactionReference;
  budget: ExecutionUnits;
}

/**
 * Evaluate execution units of a serialized transaction. This expects a base16
 * CBOR-encoded transaction as obtained from the cardano-cli or
 * cardano-multiplatform-lib and returns execution units calculated for each of
 * the transaction's redeemers.
 *
 * @category TransactionSubmission
 */
export function evaluateTransaction (context: InteractionContext, serializedTransaction: string, additionalUtxo?: Utxo) {
  return Method<Request, Response, EvaluationResult[]>(
    {
      method: 'evaluateTransaction',
      params: {
        ...(additionalUtxo !== undefined ? { additionalUtxo } : {}),
        transaction: { cbor: serializedTransaction }
      }
    },
    { handler },
    context
  )
}

/** @Internal */
export function handler (
  response: Response,
  resolve: (value?: EvaluationResult[]) => void,
  reject: (reason?: any) => void
) {
  if (isEvaluateTransactionSuccess(response)) {
    resolve(response.result)
  } else {
    reject(response)
  }
}

/** @Internal */
export function isEvaluateTransactionSuccess (response: any): response is Success {
  return Array.isArray((response as Success)?.result)
}
