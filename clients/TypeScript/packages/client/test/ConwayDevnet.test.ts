// Every connection of these tests checks its answers against the JSON schema.
import {
  asNumbers,
  checkedInteractionContext as dummyInteractionContext,
  readAsGenesisFile,
  schemaMismatches
} from './helpers'
import { createChainSynchronizationClient } from '../src/ChainSynchronization'
import { InteractionContext, Method } from '../src/Connection'
import { createLedgerStateQueryClient, genesisConfiguration } from '../src/LedgerStateQuery'
import { createMempoolMonitoringClient, MempoolMonitoringClient } from '../src/MempoolMonitoring'
import { evaluateTransaction, EvaluationResult, submitTransaction } from '../src/TransactionSubmission'
import { MempoolSizeAndCapacity, Transaction } from '@cardano-ogmios/schema'
import { execFileSync } from 'child_process'
import { readFileSync, statSync } from 'fs'
import { inspect } from 'util'

// Set by scripts/conway-devnet-test.sh. Without CONWAY_TX_ID, these tests are skipped.
const transactionCbor = process.env.CONWAY_TX_CBOR
const transactionId = process.env.CONWAY_TX_ID
const producerPid = process.env.CONWAY_PRODUCER_PID
const dumpFile = process.env.CONWAY_DUMP_FILE
const unregisteredDRep = process.env.CONWAY_UNREGISTERED_DREP
const unregisteredDRepTransactionCbor = process.env.CONWAY_UNREGISTERED_DREP_TX_CBOR
const wrongTreasuryTransactionCbor = process.env.CONWAY_WRONG_TREASURY_TX_CBOR
const dijkstraGenesisFile = process.env.CONWAY_DIJKSTRA_GENESIS

// Pause a process with SIGSTOP, and wait until it is stopped.
const pause = async (pid: number) => {
  process.kill(pid, 'SIGSTOP')
  while (!execFileSync('ps', ['-o', 'stat=', '-p', String(pid)]).toString().trim().startsWith('T')) {
    await new Promise(resolve => setTimeout(resolve, 10))
  }
}

// Send a request to Ogmios, and give its whole answer: a result or an error.
const call = (context: InteractionContext, method: string, params?: object) =>
  Method<{ method: string, params?: object }, { method: string, result?: unknown, error?: unknown }, { result?: unknown, error?: unknown }>(
    { method, params },
    { handler: (response, resolve) => resolve(response) },
    context
  )

// The queries that the other tests do not make, with parameters where they need them.
const queries: Array<[string, object?]> = [
  ['queryLedgerState/constitution'],
  ['queryLedgerState/constitutionalCommittee'],
  ['queryLedgerState/delegateRepresentatives', {}],
  ['queryLedgerState/eraStart'],
  ['queryLedgerState/eraSummaries'],
  ['queryLedgerState/governanceProposals', {}],
  ['queryLedgerState/liveStakeDistribution'],
  ['queryLedgerState/nonces'],
  ['queryLedgerState/operationalCertificates'],
  ['queryLedgerState/projectedRewards', { stake: [{ ada: { lovelace: 1000000000 } }] }],
  ['queryLedgerState/protocolParameters'],
  ['queryLedgerState/rewardAccountSummaries', { keys: ['00'.repeat(28)] }],
  ['queryLedgerState/rewardsProvenance'],
  ['queryLedgerState/stakePools', {}],
  ['queryLedgerState/stakePoolsPerformances'],
  ['queryLedgerState/treasuryAndReserves'],
  ['queryLedgerState/utxo'],
  ['queryNetwork/blockHeight'],
  ['queryNetwork/genesisConfiguration', { era: 'byron' }],
  ['queryNetwork/genesisConfiguration', { era: 'shelley' }],
  ['queryNetwork/genesisConfiguration', { era: 'alonzo' }],
  ['queryNetwork/genesisConfiguration', { era: 'conway' }],
  ['queryNetwork/startTime'],
  ['queryNetwork/tip']
]

const describeOnDevnet = transactionId === undefined ? describe.skip : describe

describeOnDevnet('Conway devnet', () => {
  // Once submitted, the transaction spends the output of the script, and can
  // no longer be evaluated. So it is evaluated, then submitted, once, first.
  let evaluation: EvaluationResult[] | undefined
  let submittedId: string | undefined
  // The next block takes the transaction out of the mempool. So the mempool
  // snapshot is taken by acquireMempool() in beforeAll, right after the submission.
  let mempool: MempoolMonitoringClient

  beforeAll(async () => {
    if (transactionCbor === undefined || producerPid === undefined) {
      throw new Error('CONWAY_TX_CBOR or CONWAY_PRODUCER_PID is not set: run this test through scripts/conway-devnet-test.sh')
    }
    mempool = await createMempoolMonitoringClient(await dummyInteractionContext())
    const context = await dummyInteractionContext()
    try {
      evaluation = await evaluateTransaction(context, transactionCbor)
      // Ogmios is connected to a relay. While the block producer is paused, no
      // block can take the transaction out of the mempool before the snapshot.
      await pause(Number(producerPid))
      submittedId = await submitTransaction(context, transactionCbor)
      await mempool.acquireMempool()
    } catch (error) {
      // The errors of the client have an empty stack, which Jest shows as an empty message.
      throw new Error(`Evaluating or submitting the transaction, or taking the mempool snapshot, failed: ${inspect(error, { depth: null })}`)
    } finally {
      context.socket.close()
      process.kill(Number(producerPid), 'SIGCONT')
    }
  })

  afterAll(async () => {
    await mempool?.shutdown()
  })

  it('evaluates a transaction that spends from a PlutusV3 script', () => {
    expect(evaluation).toEqual([{
      validator: { purpose: 'spend', index: 0 },
      budget: { memory: expect.any(Number), cpu: expect.any(Number) }
    }])
  })

  it('submits a transaction that spends from a PlutusV3 script', () => {
    expect(submittedId).toBe(transactionId)
  })

  it('reads the transaction from the mempool', async () => {
    expect(submittedId).toBeDefined()
    let has: boolean
    let size: MempoolSizeAndCapacity
    let tx: Transaction | null
    try {
      has = await mempool.hasTransaction(transactionId as string)
      size = await mempool.sizeOfMempool()
      tx = await mempool.nextTransaction({ fields: 'all' })
      while (tx !== null && tx.id !== transactionId) {
        tx = await mempool.nextTransaction({ fields: 'all' })
      }
      await mempool.releaseMempool()
    } catch (error) {
      // The errors of the client have an empty stack, which Jest shows as an empty message.
      throw new Error(`Reading the mempool failed: ${inspect(error, { depth: null })}`)
    }

    expect(has).toBe(true)
    expect(size.transactions.count).toBeGreaterThanOrEqual(1)
    expect(tx?.id).toBe(transactionId)
  })

  it('reads the transaction from a block', async () => {
    // Jest 26 runs the tests even when beforeAll fails. Without a submitted
    // transaction, the blocks would be read until the test times out.
    expect(submittedId).toBeDefined()
    const context = await dummyInteractionContext()
    let found : (tx: Transaction) => void
    const transaction = new Promise<Transaction>(resolve => { found = resolve })
    const client = await createChainSynchronizationClient(context, {
      rollBackward: async (_response, nextBlock) => {
        nextBlock()
      },
      rollForward: async ({ block }, nextBlock) => {
        const tx = block.type === 'praos'
          ? block.transactions?.find(tx => tx.id === transactionId)
          : undefined
        if (tx !== undefined) {
          found(tx)
        } else {
          nextBlock()
        }
      }
    })
    await client.resume(['origin'], 1)
    try {
      const tx = await transaction

      expect(tx.id).toBe(transactionId)
      expect(Object.values(tx.scripts ?? {}).map(script => script.language)).toEqual(['plutus:v3'])
    } finally {
      await client.shutdown()
    }
  })

  it('acquires a ledger state, queries it, and releases it', async () => {
    const client = await createLedgerStateQueryClient(await dummyInteractionContext())
    let epoch: number
    try {
      await client.acquireLedgerState(await client.ledgerTip())
      epoch = await client.epoch()
      await client.releaseLedgerState()
    } catch (error) {
      // The errors of the client have an empty stack, which Jest shows as an empty message.
      throw new Error(`Querying an acquired ledger state failed: ${inspect(error, { depth: null })}`)
    } finally {
      await client.shutdown()
    }

    expect(epoch).toEqual(expect.any(Number))
  })

  it('dumps the ledger state to a file', async () => {
    if (dumpFile === undefined) {
      throw new Error('CONWAY_DUMP_FILE is not set: run this test through scripts/conway-devnet-test.sh')
    }
    const context = await dummyInteractionContext()
    try {
      const answer = await call(context, 'queryLedgerState/dump', { to: dumpFile })

      expect(answer.error).toBeUndefined()
      expect(statSync(dumpFile).size).toBeGreaterThan(0)
    } finally {
      context.socket.close()
    }
  })

  it('rejects a vote delegation to a DRep that is not registered', async () => {
    if (unregisteredDRep === undefined || unregisteredDRepTransactionCbor === undefined) {
      throw new Error('CONWAY_UNREGISTERED_DREP or CONWAY_UNREGISTERED_DREP_TX_CBOR is not set: run this test through scripts/conway-devnet-test.sh')
    }
    const context = await dummyInteractionContext()
    try {
      const answer = await call(context, 'submitTransaction', { transaction: { cbor: unregisteredDRepTransactionCbor } })

      expect(answer.error).toMatchObject({
        code: 3153,
        data: { unknownDelegateRepresentative: { type: 'registered', from: 'verificationKey', id: unregisteredDRep } }
      })
    } finally {
      context.socket.close()
    }
  })

  it('rejects a wrong current treasury value', async () => {
    if (wrongTreasuryTransactionCbor === undefined) {
      throw new Error('CONWAY_WRONG_TREASURY_TX_CBOR is not set: run this test through scripts/conway-devnet-test.sh')
    }
    const context = await dummyInteractionContext()
    try {
      const answer = await call(context, 'submitTransaction', { transaction: { cbor: wrongTreasuryTransactionCbor } })

      expect(answer.error).toMatchObject({
        code: 3158,
        message: expect.stringContaining('current treasury value'),
        data: {
          providedWithdrawal: { ada: { lovelace: BigInt(1) } },
          computedWithdrawal: { ada: { lovelace: expect.any(BigInt) } }
        }
      })
    } finally {
      context.socket.close()
    }
  })

  queries.forEach(([method, params]) => {
    it(`answers ${method}${params === undefined ? '' : ` ${JSON.stringify(params)}`}`, async () => {
      const context = await dummyInteractionContext()
      try {
        const answer = await call(context, method, params)

        expect(answer.error).toBeUndefined()
        expect(answer).toHaveProperty('result')
      } finally {
        context.socket.close()
      }
    })
  })

  it('reads the same Dijkstra genesis configuration as the genesis file', async () => {
    if (dijkstraGenesisFile === undefined) {
      throw new Error('CONWAY_DIJKSTRA_GENESIS is not set: run this test through scripts/conway-devnet-test.sh')
    }
    const fromFile = JSON.parse(readFileSync(dijkstraGenesisFile, 'utf8'))
    const context = await dummyInteractionContext()
    try {
      const genesis = await genesisConfiguration(context, 'dijkstra')
      expect(asNumbers(readAsGenesisFile(genesis, fromFile))).toEqual(asNumbers(fromFile))
    } finally {
      context.socket.close()
    }
  })

  // Runs last, so it sees the answers of all the tests above.
  it('gives answers that match the JSON schema', () => {
    expect(schemaMismatches).toEqual([])
  })
})
