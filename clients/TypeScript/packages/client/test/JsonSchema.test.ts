import { schemaMismatch } from './helpers'
import { readdirSync, readFileSync } from 'fs'
import { join, relative } from 'path'

// The test vectors of the server: one JSON-RPC message per file.
const vectors = join(__dirname, '../../../../../server/test/vectors')

const filesIn = (dir: string): string[] =>
  readdirSync(dir, { withFileTypes: true }).flatMap(entry =>
    entry.isDirectory() ? filesIn(join(dir, entry.name)) : [join(dir, entry.name)]
  )

describe('JSON schema', () => {
  it('matches every test vector of the server', () => {
    const mismatches = filesIn(vectors)
      .map(file => [relative(vectors, file), schemaMismatch(JSON.parse(readFileSync(file, 'utf8')))])
      .filter(([, mismatch]) => mismatch !== undefined)

    expect(mismatches).toEqual([])
  })
})
