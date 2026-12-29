// Every connection of these tests checks its answers against the JSON schema.
import {
  asNumbers,
  checkedInteractionContext as dummyInteractionContext,
  fromOgmios,
  readAsGenesisFile,
  schemaMismatches
} from './helpers'
import { createChainSynchronizationClient } from '../src/ChainSynchronization'
import { genesisConfiguration, governanceProposals, networkTip, protocolParameters } from '../src/LedgerStateQuery'
import { createMempoolMonitoringClient, MempoolMonitoringClient } from '../src/MempoolMonitoring'
import { evaluateTransaction, EvaluationResult, submitTransaction } from '../src/TransactionSubmission'
import { GovernanceProposalState, ProtocolParameters, Transaction } from '@cardano-ogmios/schema'
import { execFileSync } from 'child_process'
import { readFileSync } from 'fs'
import { inspect } from 'util'

// Set by scripts/dijkstra-devnet-test.sh. Without DIJKSTRA_TX_ID, these tests are skipped.
const transactionCbor = process.env.DIJKSTRA_TX_CBOR
const transactionId = process.env.DIJKSTRA_TX_ID
const subTransactionId = process.env.DIJKSTRA_SUB_TX_ID
const producerPid = process.env.DIJKSTRA_PRODUCER_PID
const protocolParametersFile = process.env.DIJKSTRA_PROTOCOL_PARAMETERS
const genesisFile = process.env.DIJKSTRA_GENESIS
const alonzoGenesisFile = process.env.DIJKSTRA_ALONZO_GENESIS
const plutusTransactionCbor = process.env.DIJKSTRA_PLUTUS_TX_CBOR
const plutusTransactionId = process.env.DIJKSTRA_PLUTUS_TX_ID
const plutusBudget = process.env.DIJKSTRA_PLUTUS_BUDGET
const proposalTransactionCbor = process.env.DIJKSTRA_PROPOSAL_TX_CBOR
const proposalTransactionId = process.env.DIJKSTRA_PROPOSAL_TX_ID
const subOutputSpendCbor = process.env.DIJKSTRA_SUB_OUTPUT_SPEND_CBOR
const subScriptCbor = process.env.DIJKSTRA_SUB_SCRIPT_TX_CBOR
const subScriptId = process.env.DIJKSTRA_SUB_SCRIPT_TX_ID
const subScriptSubTxIds = process.env.DIJKSTRA_SUB_SCRIPT_SUB_TX_IDS
const subScriptBudget = process.env.DIJKSTRA_SUB_SCRIPT_BUDGET
const bothScriptsCbor = process.env.DIJKSTRA_BOTH_SCRIPTS_TX_CBOR
const bothScriptsId = process.env.DIJKSTRA_BOTH_SCRIPTS_TX_ID
const bothScriptsSubTxId = process.env.DIJKSTRA_BOTH_SCRIPTS_SUB_TX_ID
const bothScriptsBudget = process.env.DIJKSTRA_BOTH_SCRIPTS_BUDGET
const bothScriptsSubBudget = process.env.DIJKSTRA_BOTH_SCRIPTS_SUB_BUDGET

// Both transactions decode as Babbage transactions. Their inputs do not exist.
// The first one has no scripts; the second one has its redeemers in a list.
const babbageTransactionCbor =
  '83a4008182582039786f186d94d8dd0b4fcf05d1458b18cd5fd8c6823364612f4a3c11b77e7cc700' +
  '018282581d60f8a68cd18e59a6ace848155a0e967af64f4d00cf8acee8adc95a6b0d1a05f5e10082' +
  '581d60f8a68cd18e59a6ace848155a0e967af64f4d00cf8acee8adc95a6b0d1b000000d18635a3cf' +
  '021a0002a331031878a10081825820eb94e8236e2099357fa499bfbc415968691573f25ec77435b7' +
  '949f5fdfaa5da05840c8c0c016b714adb318a9495849c8ec647bc9742ef2b4cd03b9bc8694b65a42' +
  'dbe3a2275ebcfe482c246fc8fbc34aa8dcebf18a4c3836b3ce8473e990d61c1506f6'
const babbageRedeemerListTransactionCbor =
  '84A300818258204E9A66B7E310F004893EEF615E11F8AE6C3328CF2BFDB32F6E40063636D42D7C00' +
  '018182581D70C40F9129C2684046EB02325B96CA2899A6FA6478C1DDE9B5C53206A51A00D59F8002' +
  '00A10581840000D8799F4D48656C6C6F2C20576F726C6421FF820000F5F6'

// Pause a process with SIGSTOP, and wait until it is stopped.
const pause = async (pid: number) => {
  process.kill(pid, 'SIGSTOP')
  while (!execFileSync('ps', ['-o', 'stat=', '-p', String(pid)]).toString().trim().startsWith('T')) {
    await new Promise(resolve => setTimeout(resolve, 10))
  }
}

// Read the blocks from the start of the chain until one has this transaction.
const transactionInBlock = async (id: string): Promise<Transaction> => {
  const context = await dummyInteractionContext()
  let found : (tx: Transaction) => void
  const transaction = new Promise<Transaction>(resolve => { found = resolve })
  const client = await createChainSynchronizationClient(context, {
    rollBackward: async (_response, nextBlock) => {
      nextBlock()
    },
    rollForward: async ({ block }, nextBlock) => {
      const tx = block.type === 'praos'
        ? block.transactions?.find(tx => tx.id === id)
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
    return await transaction
  } finally {
    await client.shutdown()
  }
}

// The errors of the client have an empty stack, which Jest shows as an empty message.
const rethrow = (error: unknown): never => {
  throw new Error(`Evaluating or submitting the transaction failed: ${inspect(error, { depth: null })}`)
}

// Evaluate a transaction, check the result, and only then submit it.
const evaluateAndSubmit = async (cbor: string, expected: object[]): Promise<string> => {
  const context = await dummyInteractionContext()
  try {
    const evaluation = await evaluateTransaction(context, cbor).catch(rethrow)
    expect(evaluation).toHaveLength(expected.length)
    expect(evaluation).toEqual(expect.arrayContaining(expected))
    return await submitTransaction(context, cbor).catch(rethrow)
  } finally {
    context.socket.close()
  }
}

const describeOnDevnet = transactionId === undefined ? describe.skip : describe

describeOnDevnet('Dijkstra devnet', () => {
  // Each test needs the transaction submitted, so it is submitted once, first.
  let submittedId: string | undefined
  // The next block takes the transaction out of the mempool. So the mempool
  // snapshot is taken by acquireMempool() in beforeAll, right after the submission.
  let mempool: MempoolMonitoringClient
  // For the same reason, a spend of the output of the sub-transaction is
  // evaluated in beforeAll too. This is the result, or why it failed.
  let subOutputSpendEvaluation: EvaluationResult[] | string | undefined
  // The same spend, evaluated as the first request of each of 10 new connections.
  const newConnectionEvaluations: (EvaluationResult[] | string)[] = []

  beforeAll(async () => {
    if (transactionCbor === undefined || producerPid === undefined) {
      throw new Error('DIJKSTRA_TX_CBOR or DIJKSTRA_PRODUCER_PID is not set: run this test through scripts/dijkstra-devnet-test.sh')
    }
    mempool = await createMempoolMonitoringClient(await dummyInteractionContext())
    const context = await dummyInteractionContext()
    try {
      // Ogmios is connected to a relay. While the block producer is paused, no
      // block can take the transaction out of the mempool before the snapshot.
      await pause(Number(producerPid))
      submittedId = await submitTransaction(context, transactionCbor)
      await mempool.acquireMempool()
      if (subOutputSpendCbor !== undefined) {
        // Right after a submit, Ogmios can still evaluate with a mempool snapshot taken
        // just before the transaction got in, so the evaluation is tried a few times.
        for (let attempt = 0; attempt < 10; attempt++) {
          try {
            subOutputSpendEvaluation = await evaluateTransaction(context, subOutputSpendCbor)
            break
          } catch (error) {
            subOutputSpendEvaluation = inspect(error, { depth: null })
            await new Promise(resolve => setTimeout(resolve, 200))
          }
        }
        for (let connection = 0; connection < 10; connection++) {
          const newContext = await dummyInteractionContext()
          try {
            newConnectionEvaluations.push(await evaluateTransaction(newContext, subOutputSpendCbor))
          } catch (error) {
            newConnectionEvaluations.push(inspect(error, { depth: null }))
          } finally {
            newContext.socket.close()
          }
        }
      }
    } catch (error) {
      // The errors of the client have an empty stack, which Jest shows as an empty message.
      throw new Error(`Submitting the transaction or taking the mempool snapshot failed: ${inspect(error, { depth: null })}`)
    } finally {
      context.socket.close()
      process.kill(Number(producerPid), 'SIGCONT')
    }
  })

  afterAll(async () => {
    await mempool?.shutdown()
  })

  it('submits a transaction with a sub-transaction', () => {
    expect(submittedId).toBe(transactionId)
  })

  it('evaluates a spend of the output of a sub-transaction that is only in the mempool', () => {
    if (subOutputSpendCbor === undefined) {
      throw new Error('DIJKSTRA_SUB_OUTPUT_SPEND_CBOR is not set: run this test through scripts/dijkstra-devnet-test.sh')
    }
    expect(subOutputSpendEvaluation).toEqual([{
      validator: { purpose: 'spend', index: expect.any(Number) },
      budget: { memory: expect.any(Number), cpu: expect.any(Number) }
    }])
  })

  it('evaluates the same spend as the first request of new connections', () => {
    expect(newConnectionEvaluations).toEqual(Array(10).fill([{
      validator: { purpose: 'spend', index: expect.any(Number) },
      budget: { memory: expect.any(Number), cpu: expect.any(Number) }
    }]))
  })

  it('reads a transaction with a sub-transaction from the mempool', async () => {
    expect(submittedId).toBeDefined()
    let tx: Transaction | null
    try {
      tx = await mempool.nextTransaction({ fields: 'all' })
      while (tx !== null && tx.id !== transactionId) {
        tx = await mempool.nextTransaction({ fields: 'all' })
      }
    } catch (error) {
      // The errors of the client have an empty stack, which Jest shows as an empty message.
      throw new Error(`Reading the mempool failed: ${inspect(error, { depth: null })}`)
    }

    expect(tx?.id).toBe(transactionId)
    expect(tx?.subTransactions?.map(subTx => subTx.id)).toEqual([subTransactionId])
  })

  it('rejects a transaction submitted twice, and keeps the connection open', async () => {
    expect(submittedId).toBeDefined()
    const context = await dummyInteractionContext()
    try {
      // 3173: all inputs of the transaction are already spent.
      await expect(submitTransaction(context, transactionCbor as string)).rejects.toMatchObject({ code: 3173 })
      await expect(networkTip(context)).resolves.toBeDefined()
    } finally {
      context.socket.close()
    }
  })

  it('reads a transaction with a sub-transaction from a block', async () => {
    // Jest 26 runs the tests even when beforeAll fails. Without a submitted
    // transaction, the blocks would be read until the test times out.
    expect(submittedId).toBeDefined()
    const tx = await transactionInBlock(transactionId as string)

    expect(tx.id).toBe(transactionId)
    expect(tx.subTransactions?.map(subTx => subTx.id)).toEqual([subTransactionId])
  })

  it('reads the protocol parameters', async () => {
    const context = await dummyInteractionContext()
    try {
      // Only the Dijkstra era has maxReferenceScriptsSizePerTransaction.
      await expect(protocolParameters(context)).resolves.toHaveProperty('maxReferenceScriptsSizePerTransaction')
    } finally {
      context.socket.close()
    }
  })

  it('reads the same protocol parameters as cardano-cli', async () => {
    if (protocolParametersFile === undefined) {
      throw new Error('DIJKSTRA_PROTOCOL_PARAMETERS is not set: run this test through scripts/dijkstra-devnet-test.sh')
    }
    const fromCli = JSON.parse(readFileSync(protocolParametersFile, 'utf8'))
    const context = await dummyInteractionContext()
    try {
      const parameters = await protocolParameters(context)
      const read = Object.fromEntries(Object.entries(fromOgmios).map(([name, from]) => [name, from(parameters)]))
      // A parameter that cardano-cli has, and that is not in fromOgmios, makes this fail too.
      expect(asNumbers(read)).toEqual(asNumbers(fromCli))
    } finally {
      context.socket.close()
    }
  })

  it('reads the same Dijkstra genesis configuration as the genesis file', async () => {
    if (genesisFile === undefined) {
      throw new Error('DIJKSTRA_GENESIS is not set: run this test through scripts/dijkstra-devnet-test.sh')
    }
    const fromFile = JSON.parse(readFileSync(genesisFile, 'utf8'))
    const context = await dummyInteractionContext()
    try {
      const genesis = await genesisConfiguration(context, 'dijkstra')
      const read = readAsGenesisFile(genesis, fromFile)
      expect(asNumbers(read)).toEqual(asNumbers(fromFile))
    } finally {
      context.socket.close()
    }
  })

  it('reads the same Alonzo genesis configuration as the genesis file', async () => {
    if (alonzoGenesisFile === undefined) {
      throw new Error('DIJKSTRA_ALONZO_GENESIS is not set: run this test through scripts/dijkstra-devnet-test.sh')
    }
    const { extraConfig, lovelacePerUTxOWord, ...fromFile } = JSON.parse(readFileSync(alonzoGenesisFile, 'utf8'))
    // The names of the Alonzo genesis file that differ from the names of cardano-cli.
    const cliNames: { [name: string]: string } = {
      executionPrices: 'executionUnitPrices',
      maxTxExUnits: 'maxTxExecutionUnits',
      maxBlockExUnits: 'maxBlockExecutionUnits'
    }
    const context = await dummyInteractionContext()
    try {
      const genesis = await genesisConfiguration(context, 'alonzo')
      const parameters = genesis.updatableParameters as unknown as ProtocolParameters
      const read = Object.fromEntries(Object.keys(fromFile).map(name => [name, fromOgmios[cliNames[name] ?? name](parameters)]))
      // The devnet starts in the Conway era, so the node uses the cost models of extraConfig over the ones of costModels.
      // cardano-testnet writes the same PlutusV1 model in both places, so this check cannot tell which one Ogmios shows.
      // The unit tests of the server check that with an extraConfig model that differs.
      const costModels = { ...fromFile.costModels, ...extraConfig?.costModels }
      expect(asNumbers(read)).toEqual(asNumbers({ ...fromFile, costModels }))
      // Ogmios gives the deposit per byte, and the genesis file per word of 8 bytes.
      expect(asNumbers(parameters.minUtxoDepositCoefficient)).toBe(Math.floor(lovelacePerUTxOWord / 8))
    } finally {
      context.socket.close()
    }
  })

  // The mempool is empty by now. A Dijkstra transaction in it would upgrade the
  // UTxO of the request before the transaction, and take another path.
  it('evaluates a Babbage transaction', async () => {
    const context = await dummyInteractionContext()
    try {
      await expect(evaluateTransaction(context, babbageTransactionCbor)).resolves.toEqual([])
      await expect(networkTip(context)).resolves.toBeDefined()
    } finally {
      context.socket.close()
    }
  })

  it('fails to upgrade a Babbage transaction with a list of redeemers, and keeps the connection open', async () => {
    const context = await dummyInteractionContext()
    try {
      await expect(evaluateTransaction(context, babbageRedeemerListTransactionCbor)).rejects.toMatchObject({
        code: 3004,
        data: { reason: expect.stringContaining('List encoding of redeemers not supported') }
      })
      await expect(networkTip(context)).resolves.toBeDefined()
    } finally {
      context.socket.close()
    }
  })

  it('submits a PlutusV4 spend with exactly the budget that Ogmios evaluates', async () => {
    if (plutusTransactionCbor === undefined || plutusBudget === undefined) {
      throw new Error('DIJKSTRA_PLUTUS_TX_CBOR or DIJKSTRA_PLUTUS_BUDGET is not set: run this test through scripts/dijkstra-devnet-test.sh')
    }
    const context = await dummyInteractionContext()
    let evaluation: EvaluationResult[]
    let submittedPlutusId: string
    try {
      evaluation = await evaluateTransaction(context, plutusTransactionCbor)
      submittedPlutusId = await submitTransaction(context, plutusTransactionCbor)
    } catch (error) {
      // The errors of the client have an empty stack, which Jest shows as an empty message.
      throw new Error(`Evaluating or submitting the PlutusV4 spend failed: ${inspect(error, { depth: null })}`)
    } finally {
      context.socket.close()
    }

    // The script gave the transaction the budget that Ogmios evaluated. The node runs the script with it.
    expect(evaluation).toEqual([{ validator: { purpose: 'spend', index: 0 }, budget: JSON.parse(plutusBudget) }])
    expect(submittedPlutusId).toBe(plutusTransactionId)
  })

  it('reads a submitted info action among all proposals, and by its reference', async () => {
    if (proposalTransactionCbor === undefined || proposalTransactionId === undefined) {
      throw new Error('DIJKSTRA_PROPOSAL_TX_CBOR or DIJKSTRA_PROPOSAL_TX_ID is not set: run this test through scripts/dijkstra-devnet-test.sh')
    }
    const reference = { transaction: { id: proposalTransactionId }, index: 0 }
    const context = await dummyInteractionContext()
    let byReference: GovernanceProposalState[] | undefined
    let all: GovernanceProposalState[] | undefined
    try {
      await submitTransaction(context, proposalTransactionCbor)
      // The proposal is in the ledger state once a block has the transaction.
      for (let attempt = 0; attempt < 300 && byReference?.length !== 1; attempt++) {
        await new Promise(resolve => setTimeout(resolve, 200))
        byReference = await governanceProposals(context, [reference])
      }
      all = await governanceProposals(context)
    } catch (error) {
      // The errors of the client have an empty stack, which Jest shows as an empty message.
      throw new Error(`Submitting or reading the info action failed: ${inspect(error, { depth: null })}`)
    } finally {
      context.socket.close()
    }

    const proposal = expect.objectContaining({ proposal: reference, action: { type: 'information' } })
    expect(byReference).toEqual([proposal])
    expect(all).toEqual(expect.arrayContaining([proposal]))
  })

  it('evaluates the script of a sub-transaction, and submits it with that budget', async () => {
    if (subScriptCbor === undefined || subScriptId === undefined || subScriptSubTxIds === undefined || subScriptBudget === undefined) {
      throw new Error('DIJKSTRA_SUB_SCRIPT_* are not set: run this test through scripts/dijkstra-devnet-test.sh')
    }
    const [keySubTxId, scriptSubTxId] = subScriptSubTxIds.split(' ')

    const submitted = await evaluateAndSubmit(subScriptCbor, [{
      validator: { purpose: 'spend', index: 0 },
      subTransaction: { index: 1, id: scriptSubTxId },
      budget: JSON.parse(subScriptBudget)
    }])

    expect(submitted).toBe(subScriptId)
    const tx = await transactionInBlock(subScriptId)
    expect(tx.subTransactions?.map(subTx => subTx.id)).toEqual([keySubTxId, scriptSubTxId])
  })

  it('evaluates the scripts of both levels, and submits them with those budgets', async () => {
    if (bothScriptsCbor === undefined || bothScriptsId === undefined || bothScriptsSubTxId === undefined ||
        bothScriptsBudget === undefined || bothScriptsSubBudget === undefined ||
        subScriptBudget === undefined || plutusBudget === undefined) {
      throw new Error('DIJKSTRA_BOTH_SCRIPTS_* are not set: run this test through scripts/dijkstra-devnet-test.sh')
    }
    const budget = JSON.parse(bothScriptsBudget)
    const subBudget = JSON.parse(bothScriptsSubBudget)

    const submitted = await evaluateAndSubmit(bothScriptsCbor, [{
      validator: { purpose: 'spend', index: 0 },
      budget
    }, {
      validator: { purpose: 'spend', index: 0 },
      subTransaction: { index: 0, id: bothScriptsSubTxId },
      budget: subBudget
    }])

    // The budgets are not swapped: each script costs what it costs on its own.
    expect(budget).toEqual(JSON.parse(plutusBudget))
    expect(subBudget).toEqual(JSON.parse(subScriptBudget))
    expect(subBudget.cpu).toBeGreaterThan(budget.cpu)
    expect(subBudget.memory).toBeGreaterThan(budget.memory)
    expect(submitted).toBe(bothScriptsId)
    const tx = await transactionInBlock(bothScriptsId)
    expect(tx.subTransactions?.map(subTx => subTx.id)).toEqual([bothScriptsSubTxId])
  })

  // Runs last, so it sees the answers of all the tests above.
  it('gives answers that match the JSON schema', () => {
    expect(schemaMismatches).toEqual([])
  })
})
