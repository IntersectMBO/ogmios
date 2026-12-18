// Every connection of these tests checks its answers against the JSON schema.
import { checkedInteractionContext as dummyInteractionContext, schemaMismatches } from './helpers'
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

// Pause a process with SIGSTOP, and wait until it is stopped.
const pause = async (pid: number) => {
  process.kill(pid, 'SIGSTOP')
  while (!execFileSync('ps', ['-o', 'stat=', '-p', String(pid)]).toString().trim().startsWith('T')) {
    await new Promise(resolve => setTimeout(resolve, 10))
  }
}

// Each protocol parameter of cardano-cli, and where Ogmios puts it.
const fromOgmios: { [cliName: string]: (p: ProtocolParameters) => unknown } = {
  txFeePerByte: p => p.minFeeCoefficient,
  txFeeFixed: p => p.minFeeConstant.ada.lovelace,
  minFeeRefScriptCostPerByte: p => p.minFeeReferenceScripts.base,
  refScriptCostStride: p => p.minFeeReferenceScripts.range,
  refScriptCostMultiplier: p => p.minFeeReferenceScripts.multiplier,
  maxBlockBodySize: p => p.maxBlockBodySize.bytes,
  maxBlockHeaderSize: p => p.maxBlockHeaderSize.bytes,
  maxTxSize: p => p.maxTransactionSize.bytes,
  stakeAddressDeposit: p => p.stakeCredentialDeposit.ada.lovelace,
  stakePoolDeposit: p => p.stakePoolDeposit.ada.lovelace,
  poolRetireMaxEpoch: p => p.stakePoolRetirementEpochBound,
  stakePoolTargetNum: p => p.desiredNumberOfStakePools,
  poolPledgeInfluence: p => p.stakePoolPledgeInfluence,
  monetaryExpansion: p => p.monetaryExpansion,
  treasuryCut: p => p.treasuryExpansion,
  minPoolCost: p => p.minStakePoolCost.ada.lovelace,
  utxoCostPerByte: p => p.minUtxoDepositCoefficient,
  costModels: p => Object.fromEntries(
    Object.entries(p.plutusCostModels).map(([language, model]) => [language.replace('plutus:v', 'PlutusV'), model])
  ),
  executionUnitPrices: p => ({ priceMemory: p.scriptExecutionPrices.memory, priceSteps: p.scriptExecutionPrices.cpu }),
  maxTxExecutionUnits: p => ({ memory: p.maxExecutionUnitsPerTransaction.memory, steps: p.maxExecutionUnitsPerTransaction.cpu }),
  maxBlockExecutionUnits: p => ({ memory: p.maxExecutionUnitsPerBlock.memory, steps: p.maxExecutionUnitsPerBlock.cpu }),
  maxValueSize: p => p.maxValueSize.bytes,
  collateralPercentage: p => p.collateralPercentage,
  maxCollateralInputs: p => p.maxCollateralInputs,
  protocolVersion: p => p.version,
  poolVotingThresholds: p => ({
    motionNoConfidence: p.stakePoolVotingThresholds.noConfidence,
    committeeNormal: p.stakePoolVotingThresholds.constitutionalCommittee.default,
    committeeNoConfidence: p.stakePoolVotingThresholds.constitutionalCommittee.stateOfNoConfidence,
    hardForkInitiation: p.stakePoolVotingThresholds.hardForkInitiation,
    ppSecurityGroup: p.stakePoolVotingThresholds.protocolParametersUpdate.security
  }),
  dRepVotingThresholds: p => ({
    motionNoConfidence: p.delegateRepresentativeVotingThresholds.noConfidence,
    committeeNormal: p.delegateRepresentativeVotingThresholds.constitutionalCommittee.default,
    committeeNoConfidence: p.delegateRepresentativeVotingThresholds.constitutionalCommittee.stateOfNoConfidence,
    updateToConstitution: p.delegateRepresentativeVotingThresholds.constitution,
    hardForkInitiation: p.delegateRepresentativeVotingThresholds.hardForkInitiation,
    ppNetworkGroup: p.delegateRepresentativeVotingThresholds.protocolParametersUpdate.network,
    ppEconomicGroup: p.delegateRepresentativeVotingThresholds.protocolParametersUpdate.economic,
    ppTechnicalGroup: p.delegateRepresentativeVotingThresholds.protocolParametersUpdate.technical,
    ppGovGroup: p.delegateRepresentativeVotingThresholds.protocolParametersUpdate.governance,
    treasuryWithdrawal: p.delegateRepresentativeVotingThresholds.treasuryWithdrawals
  }),
  committeeMinSize: p => p.constitutionalCommitteeMinSize,
  committeeMaxTermLength: p => p.constitutionalCommitteeMaxTermLength,
  govActionLifetime: p => p.governanceActionLifetime,
  govActionDeposit: p => p.governanceActionDeposit.ada.lovelace,
  dRepDeposit: p => p.delegateRepresentativeDeposit.ada.lovelace,
  dRepActivity: p => p.delegateRepresentativeMaxIdleTime,
  maxRefScriptSizePerBlock: p => p.maxReferenceScriptsSizePerBlock.bytes,
  maxRefScriptSizePerTx: p => p.maxReferenceScriptsSizePerTransaction.bytes,
  maxPledgeLeverage: p => p.maxStakePoolPledgeLeverage,
  minPoolMargin: p => p.minStakePoolMargin,
  leiosAnnouncementPeriodLength: p => p.leiosAnnouncementPeriodLength.milliseconds,
  leiosVotePeriodLength: p => p.leiosVotePeriodLength.milliseconds,
  leiosDiffusionPeriodLength: p => p.leiosDiffusionPeriodLength.milliseconds,
  leiosCommitteeSize: p => p.leiosCommitteeSize,
  leiosQuorumStakeThreshold: p => p.leiosQuorumStakeThreshold,
  maxEndorserBlockReferencesSize: p => p.maxEndorserBlockReferencesSize.bytes,
  maxEndorserBlockTxsSize: p => p.maxEndorserBlockTransactionsSize.bytes,
  maxEndorserBlockExecutionUnits: p => ({ memory: p.maxExecutionUnitsPerEndorserBlock.memory, steps: p.maxExecutionUnitsPerEndorserBlock.cpu }),
  maxRefScriptSizePerEndorserBlock: p => p.maxReferenceScriptsSizePerEndorserBlock.bytes,
  perasMinCandidateBlockAge: p => p.perasMinCandidateBlockAge,
  perasHealingFactor: p => p.perasHealingFactor,
  perasCertBoost: p => p.perasCertificateBoost,
  perasTargetCommitteeSize: p => p.perasTargetCommitteeSize,
  perasBootstrapRound: p => p.perasBootstrapRound,
  perasQuorumThresholdSafetyMargin: p => p.perasQuorumThresholdSafetyMargin,
  refInputsCostPerMultiAssetPolicy: p => p.referenceInputsCostPerMultiAssetPolicy.ada.lovelace,
  refInputsCostPerDatumByte: p => p.referenceInputsCostPerDatumByte
}

// cardano-cli writes plain numbers. Ogmios writes ratios such as "3/4", and the client may give big integers.
const asNumbers = (value: unknown): unknown => {
  if (typeof value === 'bigint') {
    return Number(value)
  }
  if (typeof value === 'string' && /^-?\d+\/\d+$/.test(value)) {
    const [numerator, denominator] = value.split('/')
    return Number(numerator) / Number(denominator)
  }
  if (Array.isArray(value)) {
    return value.map(asNumbers)
  }
  if (value !== null && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value).map(([key, item]) => [key, asNumbers(item)]))
  }
  return value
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
      expect(tx.subTransactions?.map(subTx => subTx.id)).toEqual([subTransactionId])
    } finally {
      await client.shutdown()
    }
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
      // The genesis file uses the names of cardano-cli, and Ogmios gives the same fields as in the protocol parameters.
      const parameters = genesis.updatableParameters as unknown as ProtocolParameters
      const read = Object.fromEntries(Object.keys(fromFile).map(name => [
        name,
        name === 'plutusV4CostModel' ? parameters.plutusCostModels['plutus:v4'] : fromOgmios[name](parameters)
      ]))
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

  // Runs last, so it sees the answers of all the tests above.
  it('gives answers that match the JSON schema', () => {
    expect(schemaMismatches).toEqual([])
  })
})
