// Run with a native JSONL file. No layout, browser-default typing or OS clipboard.
import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'
import { isDeepStrictEqual } from 'node:util'
import { JSDOM } from 'jsdom'

const { window } = new JSDOM('<body></body>', { pretendToBeVisual: true })
globalThis.window = window
for (const key of ['document', 'Node', 'HTMLElement', 'MutationObserver', 'KeyboardEvent',
  'getComputedStyle', 'requestAnimationFrame', 'cancelAnimationFrame']) globalThis[key] = window[key]
const { Editor } = await import('@tiptap/core')
const { StarterKit } = await import('@tiptap/starter-kit')
const { TextSelection } = await import('@tiptap/pm/state')

const native = new Map()
for (const line of readFileSync(process.argv[2], 'utf8').trim().split('\n')) {
  const { id, ...row } = JSON.parse(line)
  assert(!native.has(id), id)
  native.set(id, row)
}
const results = {}
const p = text => '<p>' + text + '</p>'
const item = text => '<li>' + p(text) + '</li>'
const list = (ordered, items, start = 1) => {
  const tag = ordered ? 'ol' : 'ul'
  const attrs = start === 1 ? '' : ' start="' + start + '"'
  return '<' + tag + attrs + '>' + items.map(item).join('') + '</' + tag + '>'
}
const code = text => '<pre><code class="language-swift">' + text + '</code></pre>'

// Flatten only the fixture schema. Convert node positions to Haru UTF-16 offsets.
function snapshot({ doc, selection }) {
  let text = '', caret, rows = 0
  const marks = []
  const mark = (name, start) => marks.push(name + ':' + start + '+' + (text.length - start))
  function visit(node, depth = 0, prefix = '') {
    const type = node.type.name
    if (node.isTextblock) {
      if (rows++) text += '\n'
      text += prefix
      const start = text.length
      if (selection.$from.parent === node) caret = start + selection.$from.parentOffset
      node.forEach(child => {
        const offset = text.length
        if (child.type.name === 'hardBreak') text += '\u2028'
        else { assert(child.isText); text += child.text }
        for (const m of child.marks) mark(m.type.name === 'link' ? 'url' : m.type.name, offset)
      })
      if (type === 'heading' || type === 'codeBlock') mark(type === 'heading' ? 'heading' : 'fence', start)
      return
    }
    node.forEach((child, _, i) => {
      const isList = type === 'bulletList' || type === 'orderedList'
      const marker = isList ? '  '.repeat(depth) + (type === 'bulletList' ? '• ' : (node.attrs.start + i) + '. ') : prefix
      visit(child, depth + Number(isList), i === 0 || isList ? marker : '')
    })
  }
  visit(doc)
  assert(Number.isInteger(caret) && selection.$from.sameParent(selection.$to), 'expected a text caret')
  return { text, caret, length: selection.to - selection.from, marks: marks.sort() }
}

function run(id, html, row, offset, action, length = 0) {
  const editor = new Editor({ extensions: [StarterKit.configure({ trailingNode: false })], content: html })
  try {
    const { view } = editor
    const starts = []
    view.state.doc.descendants((n, pos) => { if (n.isTextblock) starts.push(pos + 1) })
    const at = starts[row] + offset
    view.dispatch(view.state.tr.setSelection(TextSelection.create(view.state.doc, at, at + length)))
    const key = name => {
      const event = new KeyboardEvent('keydown', {
        key: name.replace('Shift-', ''), shiftKey: name.startsWith('Shift-'), bubbles: true,
      })
      const handled = view.someProp('handleKeyDown', fn => fn(view, event))
      if (id === 'A27') assert(!handled, 'recheck first-heading Backspace policy')
      else assert(handled, id + ' key unhandled: ' + name)
    }
    const type = text => {
      for (const char of text) {
        const { from, to } = view.state.selection
        const insert = () => view.state.tr.insertText(char, from, to)
        if (!view.someProp('handleTextInput', fn => fn(view, from, to, char, insert))) view.dispatch(insert())
      }
    }
    if (typeof action === 'string') key(action)
    else action({ key, type, view, editor })
    assert(native.has(id), 'missing native case ' + id)
    results[id] = { haru: native.get(id), tiptap: snapshot(view.state) }
    native.delete(id)
  } finally { editor.destroy() }
}

const bullets = list(false, ['Alpha', 'Beta'])
const nested = (text, tail = '') =>
  '<ul><li>' + p('Alpha') + list(false, [text]) + '</li>' + tail + '</ul>'
const heading = '<h1>abcdef</h1>'
run('L01', list(true, ['Alpha', 'Beta', 'Gamma']), 0, 2, 'Enter')
run('L02', bullets, 1, 0, 'Backspace')
run('L03', nested('', item('Beta')), 1, 0, 'Enter')
run('L04', nested('Beta'), 1, 0, 'Backspace')
run('L05', bullets, 0, 1, 'Enter', 2)
run('L07', bullets, 0, 5, 'Delete')
run('L09', list(true, ['Alpha', 'Beta']), 0, 2, ({ key, editor }) => { key('Enter'); assert(editor.commands.undo()) })
run('L11', bullets, 0, 3, 'Shift-Enter')
const continued = 'Alp<br>ha'
run('L11-return', list(false, [continued, 'Beta']), 0, 5, 'Enter')
run('L11-indent', list(false, ['Parent', continued]), 1, 5, 'Tab')
run('L11-lift', '<ul><li>' + p('Parent') + list(false, [continued]) + '</li></ul>', 1, 5, 'Shift-Tab')
run('L02-second', bullets, 1, 0, ({ key }) => { key('Backspace'); key('Backspace') })
const nine = list(true, ['Alpha', 'Beta'], 9)
for (const stage of ['split', 'undo', 'redo']) {
  run('L09-' + stage, nine, 0, 1, ({ key, editor }) => {
    key('Enter')
    if (stage !== 'split') assert(editor.commands.undo())
    if (stage === 'redo') assert(editor.commands.redo())
  }, 2)
}
run('L05-nested', '<ul><li>' + p('Parent') + nine + '</li>' + item('End') + '</ul>', 1, 1, 'Enter', 2)
run('H06', heading, 0, 3, 'Shift-Enter')
run('H07', heading, 0, 3, 'Enter')
const paste = text => ({ view }) => assert(view.pasteText(text, new window.Event('paste')))
run('P01', code('abcdef'), 0, 3, paste('xx'))
run('P02', code('abcdef'), 0, 3, paste('xx'))
run('P03', p('<strong>abcdef</strong>'), 0, 3, paste('xx'))
run('P04', heading, 0, 3, paste('xx'))
run('A25', p('a*hi*b'), 0, 0, paste('https://example.org'), 6)
run('A26', p('Prior') + p(''), 1, 0, ({ type, key }) => { type('**hey**'); key('Backspace') })
run('A27', heading, 0, 0, 'Backspace')
for (const n of [2, 3]) run('code' + n, code('foo'), 0, 3, ({ key }) => {
  for (let i = 0; i < n; i++) key('Enter')
})
assert.equal(native.size, 0)
window.close()
const baseline = JSON.parse(readFileSync(new URL('./baseline.json', import.meta.url)))
assert.deepEqual(Object.keys(results), Object.keys(baseline))
let matches = 0
for (const [id, row] of Object.entries(results)) {
  const equal = isDeepStrictEqual(row.haru, row.tiptap)
  if (equal) matches++
  const changed = !isDeepStrictEqual(row, baseline[id])
  console.log(id, equal ? 'match' : 'difference', changed ? 'CHANGED' : '')
  if (changed) {
    console.error({ expected: baseline[id], actual: row })
    process.exitCode = 1
  }
}
console.log(matches, 'matching snapshots out of', Object.keys(results).length)
if (process.argv.includes('--strict') && matches !== Object.keys(results).length) process.exitCode = 1
