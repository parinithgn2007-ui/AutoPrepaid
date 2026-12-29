import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import path from 'node:path'

const projectRoot = path.resolve(import.meta.dirname, '../..')
const functionsRoot = path.join(projectRoot, 'supabase/functions')
const migrationPath = path.join(projectRoot, 'supabase/migrations/20261230020000_phase5_backend_workflows.sql')

function listTypeScriptFiles(directory) {
  return fs.readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const entryPath = path.join(directory, entry.name)
    return entry.isDirectory() ? listTypeScriptFiles(entryPath) : entryPath.endsWith('.ts') ? [entryPath] : []
  })
}

test('Edge Function TypeScript files parse and transpile without syntax errors', () => {
  const files = listTypeScriptFiles(functionsRoot)
  assert.ok(files.length > 0)
  const errors = []
  for (const fileName of files) {
    const source = fs.readFileSync(fileName, 'utf8')
    try { stripTypeScriptTypes(source, { mode: 'strip', sourceUrl: path.relative(projectRoot, fileName) }) }
    catch (error) { errors.push(`${path.relative(projectRoot, fileName)}: ${error instanceof Error ? error.message : 'parse error'}`) }
  }
  assert.deepEqual(errors, [])
})

test('Phase 5 SQL function dollar quotes are balanced', () => {
  const source = fs.readFileSync(migrationPath, 'utf8')
  const tags = [...source.matchAll(/\$[A-Za-z_]*\$/g)].map((match) => match[0])
  const counts = new Map()
  for (const tag of tags) counts.set(tag, (counts.get(tag) ?? 0) + 1)
  for (const [tag, count] of counts) assert.equal(count % 2, 0, `Unbalanced SQL dollar quote ${tag}`)
  assert.ok(tags.length > 0)
})
