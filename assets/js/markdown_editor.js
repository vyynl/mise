const escapeHtml = (value) =>
  String(value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;")

const INLINE_TOKEN = /(`[^`]+`|!?\[[^\]]*\]\([^)]+\)|\*\*[^*]+\*\*|__[^_]+__|\*[^*\n]+\*|_[^_\n]+_)/

const safeUrl = (url) => /^(?:https?:\/\/|mailto:|\/|#)/i.test(String(url).trim())

const renderInlineEscaped = (escaped) => {
  const parts = escaped.split(INLINE_TOKEN)
  return parts.map(renderInlineToken).join("")
}

const renderInline = (text) => renderInlineEscaped(escapeHtml(text))

const renderInlineToken = (token) => {
  if (!token) return ""

  if (token.startsWith("`") && token.endsWith("`")) {
    return `<code>${token.slice(1, -1)}</code>`
  }

  if (token.startsWith("![")) {
    const match = token.match(/^!\[([^\]]*)\]\(([^)]+)\)$/)
    if (!match) return escapeNewlines(token)
    const [, alt, url] = match
    return safeUrl(url) ? `<img src="${url}" alt="${alt}" loading="lazy" />` : alt
  }

  if (token.startsWith("[")) {
    const match = token.match(/^\[([^\]]+)\]\(([^)]+)\)$/)
    if (!match) return escapeNewlines(token)
    const [, label, url] = match
    return safeUrl(url)
      ? `<a href="${String(url).trim()}">${renderInlineEscaped(label)}</a>`
      : renderInlineEscaped(label)
  }

  if (token.startsWith("**") && token.endsWith("**")) {
    return `<strong>${renderInlineEscaped(token.slice(2, -2))}</strong>`
  }

  if (token.startsWith("__") && token.endsWith("__")) {
    return `<strong>${renderInlineEscaped(token.slice(2, -2))}</strong>`
  }

  if (token.startsWith("*") && token.endsWith("*")) {
    return `<em>${renderInlineEscaped(token.slice(1, -1))}</em>`
  }

  if (token.startsWith("_") && token.endsWith("_")) {
    return `<em>${renderInlineEscaped(token.slice(1, -1))}</em>`
  }

  return escapeNewlines(token)
}

const escapeNewlines = (token) => token.replace(/\n/g, "<br />")

const isFence = (line) => /^\s*```/.test(line)
const isHeading = (line) => /^\s{0,3}#{1,6}\s+/.test(line)
const isHr = (line) => /^\s{0,3}([-*_]\s*){3,}$/.test(line)
const isQuote = (line) => /^\s{0,3}>\s?/.test(line)
const ulMatch = (line) => line.match(/^\s{0,3}[-*+]\s+(.*)$/)
const olMatch = (line) => line.match(/^\s{0,3}\d+[.)]\s+(.*)$/)

const splitTableRow = (line) =>
  String(line)
    .trim()
    .replace(/^\|/, "")
    .replace(/\|$/, "")
    .split(/(?<!\\)\|/)
    .map((cell) => cell.trim().replace(/\\\|/g, "|"))

const isTableSeparator = (line) => {
  const cells = splitTableRow(line)
  return cells.length > 0 && cells.every((cell) => /^:?-{3,}:?$/.test(cell))
}

const tableStartAt = (lines, index) =>
  index + 1 < lines.length && lines[index].includes("|") && isTableSeparator(lines[index + 1])

const startsBlock = (lines, index) =>
  isFence(lines[index]) ||
  isHeading(lines[index]) ||
  isHr(lines[index]) ||
  tableStartAt(lines, index) ||
  isQuote(lines[index]) ||
  Boolean(ulMatch(lines[index])) ||
  Boolean(olMatch(lines[index]))

const splitBlocks = (source) => {
  const lines = String(source || "")
    .replace(/\r\n?/g, "\n")
    .split("\n")
  const blocks = []
  let index = 0

  while (index < lines.length) {
    const line = lines[index]
    if (line.trim() === "") {
      index += 1
      continue
    }

    if (isFence(line)) {
      const chunk = [line]
      let next = index + 1
      while (next < lines.length) {
        chunk.push(lines[next])
        if (/^\s*```\s*$/.test(lines[next])) {
          next += 1
          break
        }
        next += 1
      }
      blocks.push(chunk.join("\n"))
      index = next
      continue
    }

    if (tableStartAt(lines, index)) {
      const chunk = [lines[index], lines[index + 1]]
      let next = index + 2
      while (next < lines.length && lines[next].trim() !== "" && lines[next].includes("|")) {
        chunk.push(lines[next])
        next += 1
      }
      blocks.push(chunk.join("\n"))
      index = next
      continue
    }

    if (isHeading(line) || isHr(line)) {
      blocks.push(line)
      index += 1
      continue
    }

    if (isQuote(line)) {
      const chunk = [line]
      let next = index + 1
      while (next < lines.length && isQuote(lines[next])) {
        chunk.push(lines[next])
        next += 1
      }
      blocks.push(chunk.join("\n"))
      index = next
      continue
    }

    if (ulMatch(line) || olMatch(line)) {
      const chunk = [line]
      let next = index + 1
      while (next < lines.length && (ulMatch(lines[next]) || olMatch(lines[next]))) {
        chunk.push(lines[next])
        next += 1
      }
      blocks.push(chunk.join("\n"))
      index = next
      continue
    }

    const chunk = [line]
    let next = index + 1
    while (
      next < lines.length &&
      lines[next].trim() !== "" &&
      !startsBlock(lines, next)
    ) {
      chunk.push(lines[next])
      next += 1
    }
    blocks.push(chunk.join("\n"))
    index = next
  }

  return blocks
}

const isTableBlock = (raw) => {
  const lines = String(raw || "").split("\n")
  return lines.length >= 2 && lines[0].includes("|") && isTableSeparator(lines[1])
}

const parseTable = (raw) => {
  const lines = String(raw || "").split("\n")
  const headers = splitTableRow(lines[0] || "")
  const separatorLine = lines[1] || ""
  const separatorCells = splitTableRow(separatorLine)
  const rows = lines.slice(2).map(splitTableRow)

  return {
    headers,
    separatorLine,
    separatorCells,
    rows: rows.map((row) => {
      const cells = row.slice(0, headers.length)
      while (cells.length < headers.length) cells.push("")
      return cells
    }),
  }
}

const formatTableRow = (cells) =>
  `| ${cells.map((cell) => String(cell).replace(/\|/g, "\\|")).join(" | ")} |`

const alignmentFor = (separatorCell) => {
  const cell = String(separatorCell || "---")
  if (cell.startsWith(":") && cell.endsWith(":")) return "center"
  if (cell.endsWith(":")) return "right"
  return "left"
}

const renderTableBlockHtml = (raw) => {
  const table = parseTable(raw)
  const alignStyle = (index) => `text-align:${alignmentFor(table.separatorCells[index])}`
  const headerHtml = table.headers
    .map(
      (cell, index) =>
        `<th contenteditable="true" spellcheck="false" style="${alignStyle(index)}">${escapeHtml(cell)}</th>`
    )
    .join("")
  const rowsHtml = table.rows
    .map((row) => {
      const cells = table.headers
        .map(
          (_header, index) =>
            `<td contenteditable="true" spellcheck="false" style="${alignStyle(index)}">${escapeHtml(row[index] || "")}</td>`
        )
        .join("")
      return `<tr>${cells}</tr>`
    })
    .join("")

  return (
    `<div class="md-table-block">` +
    `<div class="table-wrap"><table data-md-separator="${escapeHtml(table.separatorLine)}">` +
    `<thead><tr>${headerHtml}</tr></thead><tbody>${rowsHtml}</tbody></table></div>` +
    `<div class="md-table-actions">` +
    `<button type="button" data-md-table-action="add-row">+ Row</button>` +
    `<button type="button" data-md-table-action="add-column">+ Column</button>` +
    `</div></div>`
  )
}

const renderBlockHtml = (raw) => {
  const lines = String(raw || "").split("\n")
  const first = lines[0] || ""

  if (isFence(first)) {
    const closing =
      lines.length > 1 && /^\s*```\s*$/.test(lines[lines.length - 1]) ? lines.length - 1 : lines.length
    const code = lines.slice(1, closing).join("\n")
    return `<pre><code>${escapeHtml(code)}</code></pre>`
  }

  if (isHeading(first)) {
    const match = first.match(/^\s{0,3}(#{1,6})\s+(.+?)\s*#*\s*$/)
    if (match) {
      const level = Math.min(match[1].length + 1, 6)
      return `<h${level}>${renderInline(match[2])}</h${level}>`
    }
  }

  if (isHr(first)) return "<hr />"

  if (isQuote(first)) {
    const inner = lines.map((line) => line.replace(/^\s{0,3}>\s?/, "")).join("\n")
    const nested = splitBlocks(inner)
      .map((block) => renderBlockHtml(block))
      .join("")
    return `<blockquote>${nested}</blockquote>`
  }

  if (ulMatch(first) || olMatch(first)) {
    const ordered = Boolean(olMatch(first))
    const items = lines
      .map((line) => {
        const match = ordered ? olMatch(line) : ulMatch(line)
        return match ? `<li>${renderInline(match[1])}</li>` : ""
      })
      .join("")
    return ordered ? `<ol>${items}</ol>` : `<ul>${items}</ul>`
  }

  return `<p>${renderInline(lines.join("\n"))}</p>`
}

const renderMarkdown = (raw) => {
  if (isTableBlock(raw)) return renderTableBlockHtml(raw)
  return renderBlockHtml(raw)
}

const wrapSelection = (value, start, end, before, after, placeholder) => {
  const selected = value.slice(start, end)
  const inner = selected || placeholder
  const replacement = before + inner + after
  const newValue = value.slice(0, start) + replacement + value.slice(end)
  const selectedStart = start + before.length
  return {
    value: newValue,
    start: selectedStart,
    end: selectedStart + inner.length,
  }
}

const linkSelection = (value, start, end) => {
  const selected = value.slice(start, end)
  if (selected) {
    const replacement = `[${selected}](https://)`
    const urlStart = start + selected.length + 3
    return {
      value: value.slice(0, start) + replacement + value.slice(end),
      start: urlStart,
      end: urlStart + 8,
    }
  }

  const replacement = "[link text](https://)"
  return {
    value: value.slice(0, start) + replacement + value.slice(end),
    start,
    end: start + "link text".length,
  }
}

const prefixLines = (value, start, end, command) => {
  const lineStart = value.lastIndexOf("\n", start - 1) + 1
  let lineEnd = value.indexOf("\n", end)
  if (lineEnd === -1) lineEnd = value.length
  if (end > start && value[end - 1] === "\n") lineEnd = end - 1

  let counter = 1
  const lines = value.slice(lineStart, lineEnd).split("\n")
  const entries = lines.map((line) => {
    const trimmed = line.trimStart()
    const indent = line.slice(0, line.length - trimmed.length)
    let marker = ""

    if (command === "heading") {
      marker = /^#{1,6}\s+/.test(trimmed) ? "" : "## "
    } else if (command === "bullet_list") {
      marker = /^[-*+]\s+/.test(trimmed) ? "" : "- "
    } else if (command === "ordered_list") {
      if (/^\d+[.)]\s+/.test(trimmed)) {
        marker = ""
      } else {
        marker = `${counter}. `
        counter += 1
      }
    } else if (command === "quote") {
      marker = trimmed.startsWith(">") ? "" : "> "
    }

    return {
      line: `${indent}${marker}${trimmed}`,
      indentLen: indent.length,
      prefixLen: marker.length,
    }
  })

  const transformed = entries.map((entry) => entry.line).join("\n")
  const newValue = value.slice(0, lineStart) + transformed + value.slice(lineEnd)
  const originalStarts = []
  const newStarts = []
  let originalCursor = lineStart
  let newCursor = lineStart

  lines.forEach((line, index) => {
    originalStarts.push(originalCursor)
    newStarts.push(newCursor)
    originalCursor += line.length + 1
    newCursor += entries[index].line.length + 1
  })

  const mapPosition = (position) => {
    let index = 0
    for (let cursor = 0; cursor < lines.length; cursor += 1) {
      if (position >= originalStarts[cursor]) index = cursor
    }
    const column = position - originalStarts[index]
    const {indentLen, prefixLen} = entries[index]
    const mappedColumn = column <= indentLen ? indentLen + prefixLen : column + prefixLen
    return newStarts[index] + mappedColumn
  }

  const mappedStart = mapPosition(start)
  return {
    value: newValue,
    start: mappedStart,
    end: start === end ? mappedStart : mapPosition(end),
  }
}

export const MarkdownEditor = {
  mounted() {
    this.target = document.getElementById(this.el.dataset.markdownTarget)
    this.surface = this.el.querySelector("[data-markdown-surface]")
    if (!this.target || !this.surface) return

    this.placeholder = this.el.dataset.markdownPlaceholder || "Write here or use the toolbar."
    this.blocks = splitBlocks(this.target.value || "")
    this.active = null
    this.syncTimer = null
    this.localDirty = false
    this.el.classList.add("is-ready")

    this.onToolbarMouseDown = (event) => {
      if (event.target.closest("[data-markdown-command]")) event.preventDefault()
    }
    this.onToolbarClick = (event) => {
      const button = event.target.closest("[data-markdown-command]")
      if (!button || !this.el.contains(button)) return
      this.applyCommand(button.dataset.markdownCommand)
    }
    this.onSurfaceClick = (event) => this.handleSurfaceClick(event)
    this.onSurfaceInput = (event) => this.handleSurfaceInput(event)
    this.onSurfaceFocusOut = (event) => this.handleSurfaceFocusOut(event)

    this.el.addEventListener("mousedown", this.onToolbarMouseDown)
    this.el.addEventListener("click", this.onToolbarClick)
    this.surface.addEventListener("click", this.onSurfaceClick)
    this.surface.addEventListener("input", this.onSurfaceInput)
    this.surface.addEventListener("focusout", this.onSurfaceFocusOut)

    this.render()
  },

  updated() {
    this.el.classList.add("is-ready")
    this.target = document.getElementById(this.el.dataset.markdownTarget) || this.target
    if (!this.target) return

    const value = this.target.value || ""
    if (value === this.source()) {
      this.localDirty = false
      return
    }

    if (this.active || this.localDirty) {
      this.target.value = this.source()
      return
    }

    this.blocks = splitBlocks(value)
    this.render()
  },

  destroyed() {
    clearTimeout(this.syncTimer)
    this.el.removeEventListener("mousedown", this.onToolbarMouseDown)
    this.el.removeEventListener("click", this.onToolbarClick)
    this.surface.removeEventListener("click", this.onSurfaceClick)
    this.surface.removeEventListener("input", this.onSurfaceInput)
    this.surface.removeEventListener("focusout", this.onSurfaceFocusOut)
  },

  source() {
    return this.blocks.join("\n\n")
  },

  sync(dispatch) {
    if (!this.target) return
    const value = this.source()
    if (this.target.value !== value) {
      this.target.value = value
      this.localDirty = true
    }
    clearTimeout(this.syncTimer)

    if (dispatch) {
      this.target.dispatchEvent(new Event("input", { bubbles: true }))
    } else {
      this.syncTimer = setTimeout(() => {
        if (!this.target) return
        const latest = this.source()
        if (this.target.value !== latest) this.target.value = latest
        this.target.dispatchEvent(new Event("input", { bubbles: true }))
      }, 200)
    }
  },

  render() {
    if (!this.surface) return
    this.surface.innerHTML = ""

    if (this.blocks.length === 0) {
      const placeholder = document.createElement("p")
      placeholder.className = "md-placeholder"
      placeholder.textContent = this.placeholder
      this.surface.appendChild(placeholder)
      return
    }

    this.blocks.forEach((raw, index) => {
      const block = document.createElement("div")
      block.className = "md-block"
      block.dataset.mdBlock = String(index)
      block.innerHTML = renderMarkdown(raw)
      this.surface.appendChild(block)
    })
  },

  handleSurfaceClick(event) {
    const action = event.target.closest("[data-md-table-action]")
    if (action) {
      event.preventDefault()
      const block = action.closest("[data-md-block]")
      if (block) this.handleTableAction(Number(block.dataset.mdBlock), action.dataset.mdTableAction, block)
      return
    }

    const block = event.target.closest("[data-md-block]")
    if (!block) {
      if (this.active) return
      event.preventDefault()
      this.startEditingInBlankArea(event.clientY)
      return
    }

    const index = Number(block.dataset.mdBlock)
    if (event.target.closest("[contenteditable='true']")) return
    if (this.active && this.active.index === index) return
    if (isTableBlock(this.blocks[index] || "")) return

    event.preventDefault()
    if (this.active) this.endActive(false)
    this.startEditing(index)
  },

  startEditingInBlankArea(clientY) {
    if (this.blocks.length === 0) {
      this.blocks = [""]
      this.render()
      this.startEditing(0, 0)
      return
    }

    const blocks = [...this.surface.querySelectorAll("[data-md-block]")]
    let nearestIndex = 0
    let nearestDistance = Number.POSITIVE_INFINITY

    blocks.forEach((block) => {
      const rect = block.getBoundingClientRect()
      const distance =
        clientY < rect.top ? rect.top - clientY : clientY > rect.bottom ? clientY - rect.bottom : 0
      const index = Number(block.dataset.mdBlock)
      if (distance < nearestDistance) {
        nearestDistance = distance
        nearestIndex = index
      }
    })

    if (isTableBlock(this.blocks[nearestIndex] || "")) {
      this.blocks.splice(nearestIndex + 1, 0, "")
      this.render()
      this.startEditing(nearestIndex + 1, 0)
    } else {
      this.startEditing(nearestIndex)
    }
  },

  handleSurfaceInput(event) {
    const cell = event.target.closest("[contenteditable='true']")
    if (!cell) return
    const block = cell.closest("[data-md-block]")
    const table = cell.closest("table")
    if (!block || !table) return
    this.syncTableFromDom(Number(block.dataset.mdBlock), table)
  },

  handleSurfaceFocusOut(event) {
    if (event.target.closest && event.target.closest("[contenteditable='true']")) {
      this.sync(true)
    }
  },

  handleTableAction(index, action, block) {
    const table = block.querySelector("table")
    if (!table) return
    this.syncTableFromDom(index, table)
    const parsed = parseTable(this.blocks[index] || "")

    if (action === "add-row") {
      parsed.rows.push(parsed.headers.map(() => ""))
    } else if (action === "add-column") {
      parsed.headers.push(`Column ${parsed.headers.length + 1}`)
      parsed.separatorCells.push("---")
      parsed.rows.forEach((row) => row.push(""))
    }

    const separatorCells = parsed.headers.map((_, column) => {
      const cell = parsed.separatorCells[column] || "---"
      return alignmentFor(cell) === "center" ? ":---:" : alignmentFor(cell) === "right" ? "---:" : "---"
    })
    const source = [
      formatTableRow(parsed.headers),
      formatTableRow(separatorCells),
      ...parsed.rows.map(formatTableRow),
    ].join("\n")

    this.blocks[index] = source
    this.render()
    this.sync(false)
  },

  syncTableFromDom(index, table) {
    const headers = [...table.querySelectorAll("thead th")].map((cell) => cell.textContent.trim())
    const rows = [...table.querySelectorAll("tbody tr")].map((row) =>
      [...row.querySelectorAll("td")].map((cell) => cell.textContent.trim())
    )
    const originalSeparator = splitTableRow(table.dataset.mdSeparator || "")
    const separatorCells = headers.map((_header, column) => {
      const cell = originalSeparator[column] || "---"
      return alignmentFor(cell) === "center" ? ":---:" : alignmentFor(cell) === "right" ? "---:" : "---"
    })

    this.blocks[index] = [
      formatTableRow(headers),
      formatTableRow(separatorCells),
      ...rows.map(formatTableRow),
    ].join("\n")
    this.sync(false)
  },

  startEditing(index, cursorPosition) {
    const block = this.surface.querySelector(`[data-md-block="${index}"]`)
    if (!block) return

    const raw = this.blocks[index] || ""
    block.innerHTML = ""
    const input = document.createElement("textarea")
    input.className = "md-block-input"
    input.placeholder = "Write here…"
    input.value = raw
    block.appendChild(input)

    this.active = { index, textarea: input }
    this.resizeInput(input)
    input.focus()
    const position =
      typeof cursorPosition === "number" ? Math.max(0, Math.min(raw.length, cursorPosition)) : raw.length
    input.setSelectionRange(position, position)

    input.addEventListener("input", () => {
      this.blocks[index] = input.value
      this.resizeInput(input)
      this.sync(false)
    })
    input.addEventListener("keydown", (event) => this.onBlockKeyDown(event, input))
    input.addEventListener("blur", () => {
      setTimeout(() => {
        if (this.active && this.active.index === index && this.active.textarea === input) {
          this.endActive(true)
        }
      }, 0)
    })
  },

  endActive(dispatch) {
    if (!this.active) return
    const { index, textarea } = this.active
    this.active = null
    const parts = splitBlocks(textarea.value)

    if (parts.length === 0) {
      this.blocks.splice(index, 1)
    } else {
      this.blocks.splice(index, 1, ...parts)
    }

    this.render()
    this.sync(dispatch)
  },

  resizeInput(input) {
    input.style.height = "auto"
    input.style.height = `${Math.max(input.scrollHeight, 32)}px`
  },

  applyCommand(command) {
    if (command === "table") {
      this.insertTable()
      return
    }

    if (!this.active) {
      this.blocks.push("")
      this.render()
      this.startEditing(this.blocks.length - 1)
    }

    const input = this.active && this.active.textarea
    if (!input) return

    const value = input.value
    const start = input.selectionStart ?? value.length
    const end = input.selectionEnd ?? start
    let result

    if (command === "bold") {
      result = wrapSelection(value, start, end, "**", "**", "bold text")
    } else if (command === "italic") {
      result = wrapSelection(value, start, end, "*", "*", "italic text")
    } else if (command === "link") {
      result = linkSelection(value, start, end)
    } else if (["heading", "bullet_list", "ordered_list", "quote"].includes(command)) {
      result = prefixLines(value, start, end, command)
    } else {
      return
    }

    input.value = result.value
    input.setSelectionRange(result.start, result.end)
    this.resizeInput(input)
    this.blocks[this.active.index] = input.value
    this.sync(false)
  },

  insertTable() {
    let insertAt = this.blocks.length
    if (this.active) {
      const activeIndex = this.active.index
      this.endActive(false)
      insertAt = Math.min(activeIndex + 1, this.blocks.length)
    }

    const table =
      "| Column 1 | Column 2 |\n| --- | --- |\n| Value 1 | Value 2 |"
    this.blocks.splice(insertAt, 0, table)
    this.render()
    this.sync(false)

    const block = this.surface.querySelector(`[data-md-block="${insertAt}"]`)
    const cell = block && block.querySelector("th[contenteditable='true']")
    if (cell) {
      cell.focus()
      const range = document.createRange()
      range.selectNodeContents(cell)
      const selection = window.getSelection()
      if (selection) {
        selection.removeAllRanges()
        selection.addRange(range)
      }
    }
  },

  onBlockKeyDown(event, input) {
    if (event.key === "Tab") {
      event.preventDefault()
      this.indentInput(input, event.shiftKey)
      return
    }

    if (event.key === "Enter" && !event.shiftKey) {
      if (input.selectionStart !== input.selectionEnd) return
      const value = input.value
      const caret = input.selectionStart
      const lineStart = value.lastIndexOf("\n", caret - 1) + 1
      const nextBreak = value.indexOf("\n", caret)
      const lineEnd = nextBreak === -1 ? value.length : nextBreak
      const beforeCaret = value.slice(lineStart, caret)

      const unordered = beforeCaret.match(/^(\s*)([-*+])\s+(.*)$/)
      const ordered = beforeCaret.match(/^(\s*)(\d+)([.)])\s+(.*)$/)
      const quote = beforeCaret.match(/^(\s*)>\s?(.*)$/)

      if (unordered) {
        event.preventDefault()
        if (unordered[3].trim() === "") {
          this.replaceRange(input, lineStart, lineEnd, unordered[1], lineStart + unordered[1].length)
        } else {
          const insert = `\n${unordered[1]}${unordered[2]} `
          this.replaceRange(input, caret, caret, insert, caret + insert.length)
        }
        return
      }

      if (ordered) {
        event.preventDefault()
        if (ordered[4].trim() === "") {
          this.replaceRange(input, lineStart, lineEnd, ordered[1], lineStart + ordered[1].length)
        } else {
          const number = Number.parseInt(ordered[2], 10) + 1
          const insert = `\n${ordered[1]}${number}${ordered[3]} `
          this.replaceRange(input, caret, caret, insert, caret + insert.length)
        }
        return
      }

      if (quote) {
        event.preventDefault()
        if (quote[2].trim() === "") {
          this.replaceRange(input, lineStart, lineEnd, quote[1], lineStart + quote[1].length)
        } else {
          const insert = `\n${quote[1]}> `
          this.replaceRange(input, caret, caret, insert, caret + insert.length)
        }
        return
      }

      const indent = beforeCaret.match(/^\s+/)
      if (indent) {
        event.preventDefault()
        const insert = `\n${indent[0]}`
        this.replaceRange(input, caret, caret, insert, caret + insert.length)
      }
    }
  },

  indentInput(input, dedent) {
    const value = input.value
    const start = input.selectionStart
    const end = input.selectionEnd
    const lineStart = value.lastIndexOf("\n", start - 1) + 1
    const nextBreak = value.indexOf("\n", end)
    const lineEnd = nextBreak === -1 ? value.length : nextBreak

    const looksLikeList = /^\s*(?:[-*+]|\d+[.)])\s+/.test(value.slice(lineStart, lineEnd))

    if (start === end && !looksLikeList) {
      if (dedent) {
        const match = value.slice(lineStart).match(/^ {1,2}/)
        if (!match) return
        const remove = match[0].length
        const nextValue = value.slice(0, lineStart) + value.slice(lineStart + remove)
        const caret = Math.max(lineStart, start - remove)
        input.value = nextValue
        input.setSelectionRange(caret, caret)
      } else {
        const nextValue = value.slice(0, start) + "  " + value.slice(end)
        input.value = nextValue
        input.setSelectionRange(start + 2, start + 2)
      }
      this.resizeInput(input)
      this.blocks[this.active.index] = input.value
      this.sync(false)
      return
    }

    const selected = value.slice(lineStart, lineEnd)
    const lines = selected.split("\n")
    const changed = dedent
      ? lines.map((line) => line.replace(/^ {1,2}/, ""))
      : lines.map((line) => `  ${line}`)
    const replacement = changed.join("\n")
    const delta = replacement.length - selected.length
    input.value = value.slice(0, lineStart) + replacement + value.slice(lineEnd)
    const nextStart = Math.max(lineStart, start + (dedent ? Math.min(delta, 0) : 2))
    const nextEnd = Math.max(nextStart, end + delta)
    input.setSelectionRange(nextStart, nextEnd)
    this.resizeInput(input)
    this.blocks[this.active.index] = input.value
    this.sync(false)
  },

  replaceRange(input, start, end, replacement, selectionStart) {
    const value = input.value
    input.value = value.slice(0, start) + replacement + value.slice(end)
    input.setSelectionRange(selectionStart, selectionStart)
    this.resizeInput(input)
    this.blocks[this.active.index] = input.value
    this.sync(false)
  },
}
