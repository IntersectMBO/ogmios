import Ajv from 'ajv'
import { readFileSync } from 'fs'
import { join } from 'path'
import { ConnectionConfig, createInteractionContext } from '../src'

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
