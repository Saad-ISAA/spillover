// Builds what a check's terminal shows, from the fixtures or from given section bodies.
import { readFileSync } from 'node:fs'
import { gzipSync } from 'node:zlib'

export const TOOLS = ['usage', 'limit_forecast', 'moves_timeline', 'delegate_spend'] as const
type Section = { exit?: number; body?: string }
export type Sections = Partial<Record<'version' | 'server' | 'gateway' | (typeof TOOLS)[number], Section | null>>

export const fixture = (name: string) => readFileSync(new URL(`./fixtures/${name}.json`, import.meta.url), 'utf8')

/** The base64 of an answer; `changes` replaces sections, null leaves one out. */
export function payload(changes: Sections = {}): string {
  const sections: Sections = {
    version: { body: '0.1.29' },
    server: { body: '{"installed":false}' },
    ...Object.fromEntries(TOOLS.map((tool) => [tool, { body: fixture(tool) }])),
    gateway: { body: fixture('gateway') },
    ...changes
  }
  const text = Object.entries(sections)
    .filter(([, section]) => section !== null)
    .map(([name, section]) => `\n@@ ${name}\n${section!.body ?? ''}\n\n@@ exit ${section!.exit ?? 0}\n`)
    .join('')
  return gzipSync(text).toString('base64')
}

export const fold = (text: string, width: number): string[] => text.match(new RegExp(`.{1,${width}}`, 'g')) ?? []

/** Terminal lines: a prompt with the typed command, then the marked answer. */
export function terminal(nonce: string, command: string, answer: string, width = 76): string[] {
  return [
    ...fold(`me@box:~/work$ ${command}`, width),
    '',
    ...fold(`<<SPILLOVER:${nonce}:BEGIN>>`, width),
    ...fold(answer, width),
    '',
    ...fold(`<<SPILLOVER:${nonce}:END>>`, width)
  ]
}
