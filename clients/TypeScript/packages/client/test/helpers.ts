import Ajv from 'ajv'
import { readFileSync } from 'fs'
import { join } from 'path'
import { ConnectionConfig, createInteractionContext } from '../src'
import { ProtocolParameters } from '@cardano-ogmios/schema'

const _512MB = 512 * 1024 * 1024

export const dummyInteractionContext = async (
  connection: ConnectionConfig = { maxPayload: _512MB }
) => {
  return createInteractionContext(
    console.error,
    () => {},
    {
      connection: { port: 1337, ...connection },
      maxEventListeners: 99
    }
  )
}

// Why answers on the connections of checkedInteractionContext do not match the JSON schema.
export const schemaMismatches: string[] = []

// Like dummyInteractionContext, and every answer on the connection is checked against the JSON schema.
export const checkedInteractionContext = async (connection?: ConnectionConfig) => {
  const context = await dummyInteractionContext(connection)
  context.socket.on('message', (data: string) => {
    const mismatch = schemaMismatch(JSON.parse(data))
    if (mismatch !== undefined) {
      schemaMismatches.push(mismatch)
    }
  })
  return context
}

// A standard draft-07 validator, with the JSON schema of Ogmios. The schema files name their
// draft with an https URL, which ajv does not know, so ajv does not check the schema itself.
// It does check that every required field is defined, which catches a misspelt field name.
const ajv = new Ajv({ strict: false, strictRequired: true, validateSchema: false, validateFormats: false })
for (const file of ['cardano.json', 'ogmios.json']) {
  ajv.addSchema(JSON.parse(readFileSync(join(__dirname, '../../../../../docs/static', file), 'utf8')))
}
// Compiled whole once, so that a misspelt field name anywhere fails every test that uses this file.
ajv.getSchema('ogmios.json')

// Why a JSON-RPC message does not match the JSON schema, or undefined when it does. A request
// matches the schema named after its method, such as FindIntersection for findIntersection, and
// an answer the same name followed by Response. An answer without a method is an RpcError.
export const schemaMismatch = (message: { method?: string }): string | undefined => {
  const name = message.method === undefined
    ? 'RpcError'
    : message.method.split('/').map(word => word[0].toUpperCase() + word.slice(1)).join('') +
      ('result' in message || 'error' in message ? 'Response' : '')
  const validate = ajv.getSchema(`ogmios.json#/properties/${name}`)
  if (validate === undefined) {
    return `${name}: no such schema`
  }
  return validate(message) ? undefined : `${name}: ${ajv.errorsText(validate.errors)}`
}

// Each protocol parameter of cardano-cli, and where Ogmios puts it.
export const fromOgmios: { [cliName: string]: (p: ProtocolParameters) => unknown } = {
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
  refInputsCostPerMultiAssetByte: p => p.referenceInputsCostPerMultiAssetByte,
  refInputsCostPerDatumByte: p => p.referenceInputsCostPerDatumByte
}

// cardano-cli writes plain numbers. Ogmios writes ratios such as "3/4", and the client may give big integers.
export const asNumbers = (value: unknown): unknown => {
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

// The Dijkstra genesis configuration of Ogmios, under the names of the genesis file. The genesis file uses the
// names of cardano-cli, and Ogmios gives the same fields as in the protocol parameters.
export const readAsGenesisFile = (genesis: { updatableParameters?: unknown }, fromFile: object) => {
  const parameters = genesis.updatableParameters as ProtocolParameters
  return Object.fromEntries(Object.keys(fromFile).map(name => [
    name,
    name === 'plutusV4CostModel' ? parameters.plutusCostModels['plutus:v4'] : fromOgmios[name](parameters)
  ]))
}
