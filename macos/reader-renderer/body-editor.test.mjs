import test from 'node:test';
import assert from 'node:assert/strict';
import {
  resolveEditableField,
  nextSelectionState,
  getBlockFieldValue,
  setBlockFieldValue,
} from './body-editor.mjs';

test('click selects block region and second click on same region enters inline edit', () => {
  let state = { selectedIds: [], focusedField: null };

  const first = nextSelectionState(state, {
    blockId: 'b1',
    field: 'text_zh',
    orderedIds: ['b1', 'b2'],
  });
  assert.equal(first.action, 'select');
  assert.deepEqual(first.state.selectedIds, ['b1']);
  assert.deepEqual(first.state.focusedField, { blockId: 'b1', field: 'text_zh' });
  state = first.state;

  // Clicking a different field on the same block moves focus rather than editing the old field.
  const switchField = nextSelectionState(state, {
    blockId: 'b1',
    field: 'text_original',
    orderedIds: ['b1', 'b2'],
  });
  assert.equal(switchField.action, 'select');
  assert.deepEqual(switchField.state.focusedField, { blockId: 'b1', field: 'text_original' });
  state = switchField.state;

  // Clicking the focused field again enters edit mode.
  const second = nextSelectionState(state, {
    blockId: 'b1',
    field: 'text_original',
    orderedIds: ['b1', 'b2'],
  });
  assert.equal(second.action, 'beginEdit');
  assert.equal(second.blockId, 'b1');
  assert.equal(second.field, 'text_original');
});

test('additive multi-select preserves document order and toggles cleanly', () => {
  const orderedIds = ['b1', 'b2', 'b3'];
  let state = { selectedIds: ['b3'], focusedField: { blockId: 'b3', field: 'text_zh' } };

  const added = nextSelectionState(state, {
    blockId: 'b1',
    field: 'text_zh',
    additive: true,
    orderedIds,
  });
  assert.equal(added.action, 'select');
  assert.deepEqual(added.state.selectedIds, ['b1', 'b3']);
  assert.equal(added.state.focusedField, null);

  const removed = nextSelectionState(added.state, {
    blockId: 'b3',
    field: 'text_zh',
    additive: true,
    orderedIds,
  });
  assert.deepEqual(removed.state.selectedIds, ['b1']);
});

test('resolveEditableField and field accessors cover paragraph, figure, and equation blocks', () => {
  const paragraph = { kind: 'paragraph', text_original: 'Origin', text_zh: '译文' };
  assert.equal(resolveEditableField(paragraph, 'text_original', 'bilingual'), 'text_original');
  assert.equal(resolveEditableField(paragraph, null, 'bilingual'), 'text_zh');
  setBlockFieldValue(paragraph, 'text_zh', '新译文');
  assert.equal(getBlockFieldValue(paragraph, 'text_zh'), '新译文');

  const figure = { kind: 'figure', caption_original: 'Fig 1', caption_zh: '图1' };
  assert.equal(resolveEditableField(figure, null, 'original'), 'caption_original');
  setBlockFieldValue(figure, 'caption_zh', '图1改');
  assert.equal(getBlockFieldValue(figure, 'caption_zh'), '图1改');

  const eq = { kind: 'equation', latex: 'E=mc^2', plain_explanation: '质能方程' };
  assert.equal(resolveEditableField(eq, 'latex', 'bilingual'), 'latex');
  setBlockFieldValue(eq, 'plain_explanation', '爱因斯坦方程');
  assert.equal(getBlockFieldValue(eq, 'plain_explanation'), '爱因斯坦方程');
});
