// Each row owns its controls, so resizing, translation and late images never
// require synchronizing an overlay's scroll position with the reading surface.
export function mountEvidence(rows, records, send) {
  const groups = new Map();
  for (const [index, record] of records.entries()) {
    for (const blockId of new Set(record.blocks)) {
      const row = rows.get(blockId);
      if (!row || row.dataset.blockId !== blockId) continue;
      if (!groups.has(row)) {
        const group = document.createElement('div');
        group.className = 'evidence-links';
        group.setAttribute('aria-label', '段落证据');
        row.querySelector('.outline').append(group);
        groups.set(row, group);
      }
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'evidence-link ' + record.kind;
      button.dataset.index = String(index);
      button.textContent = record.label;
      button.title = record.title;
      button.setAttribute('aria-label', (record.kind === 'molecule' ? '分子 ' : record.kind === 'reaction' ? '反应 ' : record.label + ' · ') + record.title);
      button.addEventListener('click', () => send({type:'evidence', blockId, item: record.item,
        document: record.document, kind: record.kind}));
      groups.get(row).append(button);
    }
  }
  return groups.size;
}
