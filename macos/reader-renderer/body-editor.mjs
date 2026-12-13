const VALID_FIELDS = new Set([
  'text_original',
  'text_zh',
  'caption_original',
  'caption_zh',
  'latex',
  'plain_explanation',
]);

export function resolveEditableField(block, clickedField, mode = 'bilingual') {
  if (clickedField && VALID_FIELDS.has(clickedField)) {
    return clickedField;
  }
  const kind = block?.kind || 'paragraph';
  if (kind === 'figure' || kind === 'table') {
    if (mode === 'translation' || (mode === 'bilingual' && block?.caption_zh)) {
      return 'caption_zh';
    }
    return 'caption_original';
  }
  if (kind === 'equation') {
    if (mode === 'translation' && block?.plain_explanation) {
      return 'plain_explanation';
    }
    return 'latex';
  }
  if (mode === 'translation' || (mode === 'bilingual' && block?.text_zh)) {
    return 'text_zh';
  }
  return 'text_original';
}

export function nextSelectionState(current, { blockId, field, additive = false, orderedIds = [] }) {
  const prevIds = Array.isArray(current?.selectedIds) ? current.selectedIds : [];
  if (additive) {
    const exists = prevIds.includes(blockId);
    const nextSet = new Set(prevIds);
    if (exists) nextSet.delete(blockId);
    else nextSet.add(blockId);
    const ordered = orderedIds.length
      ? orderedIds.filter(id => nextSet.has(id))
      : [...nextSet];
    return {
      action: 'select',
      state: {
        selectedIds: ordered,
        focusedField: ordered.length === 1 && current?.focusedField?.blockId === ordered[0]
          ? current.focusedField
          : null,
      },
    };
  }

  if (prevIds.length === 1 && prevIds[0] === blockId) {
    if (current?.focusedField?.blockId === blockId && current?.focusedField?.field === field) {
      return {
        action: 'beginEdit',
        blockId,
        field,
        state: current,
      };
    }
    return {
      action: 'select',
      state: {
        selectedIds: [blockId],
        focusedField: { blockId, field },
      },
    };
  }

  return {
    action: 'select',
    state: {
      selectedIds: [blockId],
      focusedField: { blockId, field },
    },
  };
}

export function getBlockFieldValue(block, field) {
  if (!block) return '';
  switch (field) {
    case 'text_original':
      return block.text_original || block.section_title || '';
    case 'text_zh':
      return block.text_zh || '';
    case 'caption_original':
      return block.caption_original || '';
    case 'caption_zh':
      return block.caption_zh || block.text_zh || '';
    case 'latex':
      return block.latex || '';
    case 'plain_explanation':
      return block.plain_explanation || '';
    default:
      return '';
  }
}

export function setBlockFieldValue(block, field, value) {
  if (!block) return;
  const text = String(value ?? '');
  switch (field) {
    case 'text_original':
      block.text_original = text;
      if (block.kind === 'section_heading' && block.section_title) {
        block.section_title = text;
      }
      break;
    case 'text_zh':
      block.text_zh = text;
      break;
    case 'caption_original':
      block.caption_original = text;
      break;
    case 'caption_zh':
      block.caption_zh = text;
      break;
    case 'latex':
      block.latex = text;
      break;
    case 'plain_explanation':
      block.plain_explanation = text;
      break;
  }
}

export function createBodyEditor({
  container,
  getBlocks,
  getRowMap,
  getMode,
  renderField,
  send,
}) {
  let active = false;
  let state = { selectedIds: [], focusedField: null };
  let activeEditor = null;

  function orderedBlockIds() {
    return getBlocks().map(b => b.id);
  }

  function findBlock(blockId) {
    return getBlocks().find(b => b.id === blockId);
  }

  function refreshUI() {
    const selectedSet = new Set(state.selectedIds);
    for (const [blockId, row] of getRowMap()) {
      const content = row.querySelector('.content');
      if (!content) continue;
      const isSelected = active && selectedSet.has(blockId);
      row.classList.toggle('edit-selected', isSelected);

      for (const el of content.querySelectorAll('[data-edit-field]')) {
        const isFocused = isSelected && state.focusedField?.blockId === blockId
          && state.focusedField?.field === el.dataset.editField;
        el.classList.toggle('field-selected', isFocused);
      }

      let pill = content.querySelector('.edit-row-pill');
      if (!active || !isSelected || state.selectedIds.length <= 1) {
        pill?.remove();
        continue;
      }
      if (!pill) {
        pill = document.createElement('button');
        pill.type = 'button';
        pill.className = 'edit-row-pill selected';
        content.append(pill);
      }
      const orderIndex = state.selectedIds.indexOf(blockId) + 1;
      pill.textContent = `#${orderIndex}`;
      pill.title = '点击取消选中该段';
    }
  }

  function cleanupEditorDOM() {
    if (!activeEditor) return;
    const { targetEl, wrapper } = activeEditor;
    wrapper.remove();
    targetEl.hidden = false;
    activeEditor = null;
  }

  function commitActive() {
    if (!activeEditor) return null;
    const { blockId, field, targetEl, textarea } = activeEditor;
    const value = textarea.value;
    const block = findBlock(blockId);
    if (block) {
      setBlockFieldValue(block, field, value);
      renderField(block, field, targetEl);
    }
    cleanupEditorDOM();
    send({ type: 'bodyEditCommit', blockId, field, value });
    send({ type: 'bodyEditFocus', editing: false, blockId, field });
    return { committed: true, blockId, field, value };
  }

  function cancelActive() {
    if (!activeEditor) return false;
    const { blockId, field } = activeEditor;
    cleanupEditorDOM();
    send({ type: 'bodyEditFocus', editing: false, blockId, field });
    return true;
  }

  function autoResize(textarea) {
    textarea.style.height = 'auto';
    textarea.style.height = `${Math.max(44, textarea.scrollHeight)}px`;
  }

  function openInlineEditor(blockId, field, targetEl) {
    if (activeEditor) {
      if (activeEditor.blockId === blockId && activeEditor.field === field) return;
      commitActive();
    }
    const block = findBlock(blockId);
    if (!block || !targetEl) return;

    const computed = getComputedStyle(targetEl);
    const wrapper = document.createElement('div');
    wrapper.className = 'body-inline-wrap';

    const textarea = document.createElement('textarea');
    textarea.className = 'body-inline-editor';
    textarea.value = getBlockFieldValue(block, field);
    textarea.style.fontFamily = computed.fontFamily;
    textarea.style.fontSize = computed.fontSize;
    textarea.style.fontWeight = computed.fontWeight;
    textarea.style.lineHeight = computed.lineHeight;

    const actions = document.createElement('div');
    actions.className = 'body-inline-actions';
    const cancelBtn = document.createElement('button');
    cancelBtn.type = 'button';
    cancelBtn.className = 'body-inline-btn';
    cancelBtn.textContent = '取消';
    cancelBtn.title = '取消 (Esc)';
    cancelBtn.addEventListener('click', event => {
      event.stopPropagation();
      cancelActive();
    });
    const doneBtn = document.createElement('button');
    doneBtn.type = 'button';
    doneBtn.className = 'body-inline-btn primary';
    doneBtn.textContent = '完成';
    doneBtn.title = '完成 (⌘↵)';
    doneBtn.addEventListener('click', event => {
      event.stopPropagation();
      commitActive();
    });
    actions.append(cancelBtn, doneBtn);
    wrapper.append(textarea, actions);

    targetEl.after(wrapper);
    targetEl.hidden = true;
    activeEditor = { blockId, field, targetEl, textarea, wrapper };

    autoResize(textarea);
    textarea.focus();
    const len = textarea.value.length;
    textarea.setSelectionRange(len, len);

    send({ type: 'bodyEditFocus', editing: true, blockId, field });

    textarea.addEventListener('input', () => {
      autoResize(textarea);
      send({ type: 'bodyEditDraft', blockId, field, value: textarea.value });
    });

    textarea.addEventListener('keydown', event => {
      event.stopPropagation();
      if (event.isComposing) return;
      if ((event.metaKey || event.ctrlKey) && event.key === 'Enter') {
        event.preventDefault();
        commitActive();
      } else if (event.key === 'Escape') {
        event.preventDefault();
        cancelActive();
      }
    });
  }

  container?.addEventListener('click', event => {
    if (!active) return;
    if (event.target.closest('.outline')) return;
    if (event.target.closest('.body-inline-wrap')) return;

    const row = event.target.closest('.document-row[data-block-id]');
    if (!row) {
      if (activeEditor) commitActive();
      return;
    }
    const blockId = row.dataset.blockId;
    const block = findBlock(blockId);
    if (!block) return;

    const pillClicked = event.target.closest('.edit-row-pill');
    if (pillClicked) {
      event.stopPropagation();
      if (activeEditor) commitActive();
      const transition = nextSelectionState(state, {
        blockId,
        field: resolveEditableField(block, null, getMode()),
        additive: true,
        orderedIds: orderedBlockIds(),
      });
      state = transition.state;
      refreshUI();
      send({
        type: 'bodyEditSelect',
        blockIds: state.selectedIds,
        focusedField: state.focusedField?.field || '',
      });
      return;
    }

    if (activeEditor && (activeEditor.blockId !== blockId || event.target.closest('[data-edit-field]')?.dataset.editField !== activeEditor.field)) {
      commitActive();
    }

    const fieldEl = event.target.closest('[data-edit-field]');
    const field = resolveEditableField(block, fieldEl?.dataset.editField || null, getMode());
    const targetEl = fieldEl || row.querySelector(`[data-edit-field="${field}"]`) || row.querySelector('[data-edit-field]');
    const additive = Boolean(event.metaKey || event.shiftKey);

    const transition = nextSelectionState(state, {
      blockId,
      field,
      additive,
      orderedIds: orderedBlockIds(),
    });
    state = transition.state;
    refreshUI();
    send({
      type: 'bodyEditSelect',
      blockIds: state.selectedIds,
      focusedField: state.focusedField?.field || '',
    });

    if (transition.action === 'beginEdit' && targetEl) {
      openInlineEditor(blockId, field, targetEl);
    }
  });

  return {
    isActive: () => active,
    setMode(nextActive, selectedIds = null) {
      if (!nextActive && activeEditor) {
        cleanupEditorDOM();
      }
      active = Boolean(nextActive);
      document.documentElement?.classList?.toggle('body-edit-mode', active);
      if (!active) {
        state = { selectedIds: [], focusedField: null };
      } else if (Array.isArray(selectedIds)) {
        const valid = new Set(orderedBlockIds());
        const filtered = selectedIds.filter(id => valid.has(id));
        state = {
          selectedIds: filtered,
          focusedField: filtered.length === 1 && state.focusedField?.blockId === filtered[0]
            ? state.focusedField
            : null,
        };
      }
      refreshUI();
    },
    setSelectedIds(selectedIds) {
      if (!active) return;
      const valid = new Set(orderedBlockIds());
      const filtered = (selectedIds || []).filter(id => valid.has(id));
      state = {
        selectedIds: filtered,
        focusedField: filtered.length === 1 && state.focusedField?.blockId === filtered[0]
          ? state.focusedField
          : null,
      };
      refreshUI();
    },
    commitActive,
    cancelActive,
    refreshUI,
  };
}
