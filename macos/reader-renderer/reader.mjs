import {mountEvidence} from './evidence.mjs';
import {renderMarkdown} from './markdown.mjs';
import {attachAnnotationEditor} from './annotations.mjs';
import {duplicateTitleIds} from './document-title.mjs';
import {createBodyEditor, getBlockFieldValue} from './body-editor.mjs';
let annotationViews = new Map(), annotations = {};

let currentPaper = '', currentPaperMeta = null, blocks = [], rowMap = new Map(), style = {}, initialProgress = 0;
let outlineShown = null, outlineTransition = null, lastOutlineWidth = 250;
const send = message => window.webkit?.messageHandlers.reader?.postMessage({...message, paperId: currentPaper});
const element = (tag, className, text) => {
  const node = document.createElement(tag); node.className = className;
  if (text != null) node.textContent = text;
  return node;
};
function rich(source, className = '') {
  const node = element('div', `rich ${className}`); node.innerHTML = renderMarkdown(source); return node;
}
function editableRich(source, className, field) {
  const text = source ?? '';
  const node = rich(text, className);
  node.dataset.editField = field;
  if (!String(text).trim()) node.dataset.emptyEdit = 'true';
  return node;
}
function renderEditableField(block, field, targetEl) {
  const raw = getBlockFieldValue(block, field);
  if (!String(raw).trim()) {
    targetEl.innerHTML = '';
    targetEl.dataset.emptyEdit = 'true';
    return;
  }
  delete targetEl.dataset.emptyEdit;
  if (field === 'latex') {
    const clean = raw.trim().replace(/^\$\$|\$\$$/g, '');
    targetEl.innerHTML = renderMarkdown(`$$\n${clean}\n$$`);
  } else {
    targetEl.innerHTML = renderMarkdown(raw);
  }
}
const bodyEditor = createBodyEditor({
  container: document.getElementById?.('paper') ?? null,
  getBlocks: () => blocks,
  getRowMap: () => rowMap,
  getMode: () => style.mode || 'bilingual',
  renderField: renderEditableField,
  send,
});
function safeTable(source) {
  const parsed = new DOMParser().parseFromString(source, 'text/html');
  const allowed = new Set(['TABLE','THEAD','TBODY','TFOOT','TR','TD','TH','CAPTION','SUP','SUB','B','I','EM','STRONG','BR']);
  function clean(node) {
    if (node.nodeType === Node.TEXT_NODE) return document.createTextNode(node.textContent);
    if (node.nodeType !== Node.ELEMENT_NODE || !allowed.has(node.tagName)) return document.createTextNode('');
    const result = document.createElement(node.tagName.toLowerCase());
    for (const attr of ['colspan','rowspan']) {
      const value = node.getAttribute(attr);
      if (value && /^\d{1,3}$/.test(value)) result.setAttribute(attr, value);
    }
    result.append(...Array.from(node.childNodes, clean)); return result;
  }
  const wrapper = element('div','table-scroll');
  const table = parsed.querySelector('table');
  if (table) wrapper.append(clean(table));
  else wrapper.textContent = '表格数据为空';
  return wrapper;
}
function outline(block, index, entities, entry) {
  const node = element('aside','outline');
  const surface = element('div','outline-node');
  const button = element('button','node-jump'); button.type = 'button';
  const heading = block.kind === 'section_heading';
  if (heading) surface.classList.add('heading');
  surface.dataset.level = String(entry?.level ?? (heading ? 1 : 2));
  const role = heading ? (entry?.level > 1 ? '小节' : '章节') : block.role_in_narrative || `NODE ${index + 1}`;
  surface.append(element('span','node-meta',role + (block.page_idx == null ? '' : ` · P${block.page_idx + 1}`)));
  const generatedTitle = entry?.title || (heading ? block.text_zh || block.text_original || block.section_title : block.one_liner || block.text_zh || block.text_original);
  const title = element('strong','',generatedTitle); button.append(title);
  button.addEventListener('click', () => {
    if (bodyEditor.isActive()) {
      bodyEditor.commitActive();
      annotationViews.get(block.id)?.begin('title');
    } else {
      jump(block.id);
    }
  }); surface.append(button); node.append(surface);
  const chips = element('div','entity-chips');
  for (const id of block.entity_refs ?? []) {
    const entity = entities.get(id); if (!entity) continue;
    const chip = element('button','entity-chip',entity.name); chip.type = 'button';
    chip.addEventListener('click', () => send({type:'entity',id,blockId:block.id})); chips.append(chip);
  }
  node.append(chips);
  annotationViews.set(block.id,attachAnnotationEditor(node,block.id,generatedTitle,title,annotations[block.id],send));
  return node;
}
function content(block) {
  const cell = element('div','content');
  if (block.kind === 'section_heading') {
    const section = element('section','section-heading'); section.append(element('span','section-mark','§'));
    const heading = element('div','');
    heading.append(editableRich(block.text_original || block.section_title,'original heading-original','text_original'));
    heading.append(editableRich(block.text_zh,'translation heading-translation','text_zh'));
    section.append(heading); cell.append(section); return cell;
  }
  if (['figure','table'].includes(block.kind)) {
    const figure = element('figure','paper-figure');
    if (block.kind === 'table' && block.table_html) figure.append(safeTable(block.table_html));
    else if (block.image_path) {
      const image = element('img','paper-image'); image.src = `paperico-image://block/${encodeURIComponent(block.id)}`;
      image.alt = block.caption_zh || block.caption_original || '论文图表'; image.loading = 'lazy';
      image.addEventListener('click', () => { if (!bodyEditor.isActive()) send({type:'figure',blockId:block.id}); });
      image.addEventListener('load',scheduleProgress); figure.append(image);
    }
    const caption = element('figcaption','');
    if (block.caption_original) caption.append(editableRich(block.caption_original,'original','caption_original'));
    if (block.caption_zh || block.text_zh || block.caption_original) {
      caption.append(editableRich(block.caption_zh || block.text_zh,'translation','caption_zh'));
    }
    figure.append(caption);
    if (block.core_takeaways?.length) {
      const aside = element('aside','takeaways'); aside.append(element('strong','','图表要点'));
      for (const item of block.core_takeaways) aside.append(rich(item)); figure.append(aside);
    }
    cell.append(figure); return cell;
  }
  if (block.kind === 'equation') {
    const equation = element('div','paper-equation');
    const latex = (block.latex || '').trim().replace(/^\$\$|\$\$$/g,'');
    const eqNode = rich(`$$\n${latex}\n$$`);
    eqNode.dataset.editField = 'latex';
    if (!latex) eqNode.dataset.emptyEdit = 'true';
    equation.append(eqNode);
    equation.append(editableRich(block.plain_explanation,'explanation','plain_explanation'));
    cell.append(equation); return cell;
  }
  const paragraph = element('div','paragraph');
  paragraph.append(editableRich(block.text_original,'original','text_original'));
  paragraph.append(editableRich(block.text_zh,'translation','text_zh'));
  cell.append(paragraph); return cell;
}
function renderDocumentRows(paper, rawBlocks, excludedIds, rawOutlineEntries, rawEntities, rawEvidence) {
  annotationViews.clear();
  const excluded = new Set(excludedIds ?? []);
  blocks = rawBlocks.map(block => excluded.has(block.id)
    ? {...block,text_zh:'',caption_zh:'',plain_explanation:'',core_takeaways:[]} : block);
  rowMap.clear();
  const entities = new Map((rawEntities ?? []).map(x => [x.id,x]));
  const duplicateTitles = duplicateTitleIds(paper, blocks);
  const outlines = new Map((rawOutlineEntries ?? []).filter(x => !duplicateTitles.has(x.block_id)).map(x => [x.block_id, x]));
  const lastOutlineId = [...outlines.keys()].at(-1);
  const article = document.getElementById('paper'); article.replaceChildren();
  const row = element('div','document-row header-row');
  const label = element('aside','outline-title');
  label.append(element('strong','','论文逻辑链'),element('small','',`${outlines.size} 个节点`));
  const header = element('header','content paper-header');
  header.append(element('h1','',paper.title || paper.original_file_name || '未命名论文'));
  if (paper.title_zh && paper.title_zh !== paper.title) header.append(element('p','',paper.title_zh));
  header.append(element('div','author-line',(paper.authors?.slice(0,6).join(' · ') || paper.original_file_name) + (paper.year ? ` · ${paper.year}` : '')));
  row.append(label,header); article.append(row);
  const headerRow = row;
  for (const [index,block] of blocks.entries()) {
    // Source IDs and evidence jumps remain valid: redundant title blocks point
    // to the single document header, while their stored contents stay intact.
    if (duplicateTitles.has(block.id)) { rowMap.set(block.id, headerRow); continue; }
    const row = element('div',`document-row kind-${block.kind}`); row.id = `block-${block.id}`; row.dataset.blockId = block.id;
    row.dataset.level = String(outlines.get(block.id)?.level ?? (block.kind === 'section_heading' ? 1 : 2));
    const entry = outlines.get(block.id);
    if (excluded.has(block.id)) row.classList.add('outside-body');
    if (block.id === lastOutlineId) row.classList.add('outline-last');
    row.append(entry ? outline(block,index,entities,entry) : element('aside','outline empty'),content(block));
    rowMap.set(block.id,row); article.append(row);
  }
  const footer = element('div','document-row footer-row'); footer.append(element('span',''),element('footer','content','论文结束')); article.append(footer);
  window.papericoEvidence(rawEvidence ?? []);
}
window.papericoLoad = payload => {
  const paper = payload.paper; currentPaper = paper.id; currentPaperMeta = paper;
  currentPaperMeta._entities = payload.entities ?? [];
  currentPaperMeta._evidence = payload.evidence ?? [];
  annotations = payload.annotations ?? {};
  initialProgress = payload.progress || 0;
  window.getSelection()?.removeAllRanges(); send({type:'selectionChanged'});
  renderDocumentRows(paper, payload.blocks, payload.excluded_block_ids, payload.outline_entries, payload.entities, payload.evidence);
  bodyEditor.setMode(Boolean(payload.edit_mode), payload.selected_block_ids ?? []);
  applyStyle(style);
  document.fonts.ready.then(() => requestAnimationFrame(() => {
    window.scrollTo(0, Math.max(0, document.documentElement.scrollHeight - innerHeight) * initialProgress / 100);
    scheduleProgress(); send({type:'loaded',nodes:blocks.length,math:document.querySelectorAll('.katex').length,superscripts:document.querySelectorAll('sup').length});
  }));
};
window.papericoSetEditMode = (active, selectedIds) => {
  if (active) {
    window.getSelection()?.removeAllRanges();
    send({type:'selectionChanged'});
    window.papericoFinishAnnotation?.(true);
  } else {
    window.papericoFinishAnnotation?.(false);
  }
  bodyEditor.setMode(Boolean(active), selectedIds ?? []);
};
window.papericoCommitActiveBodyEdit = () => bodyEditor.commitActive();
window.papericoUpdateBlocks = payload => {
  if (!currentPaperMeta) return;
  const anchor = [...rowMap.entries()].find(([, row]) => row.getBoundingClientRect().bottom > 70);
  const anchorId = anchor?.[0];
  const beforeTop = anchor?.[1]?.getBoundingClientRect().top;
  bodyEditor.cancelActive();
  renderDocumentRows(
    currentPaperMeta,
    payload.blocks ?? [],
    payload.excluded_block_ids ?? [],
    payload.outline_entries ?? [],
    payload.entities ?? currentPaperMeta._entities ?? [],
    payload.evidence ?? currentPaperMeta._evidence ?? []
  );
  if (payload.evidence) currentPaperMeta._evidence = payload.evidence;
  bodyEditor.setMode(Boolean(payload.edit_mode), payload.selected_block_ids ?? []);
  if (anchorId && beforeTop != null) {
    const nextRow = rowMap.get(anchorId);
    if (nextRow) window.scrollBy(0, nextRow.getBoundingClientRect().top - beforeTop);
  }
  scheduleProgress();
};
window.papericoEvidence = records => {
  const anchor = [...rowMap.values()].find(row => row.getBoundingClientRect().bottom > 70);
  const before = anchor?.getBoundingClientRect().top;
  document.querySelectorAll('.evidence-links').forEach(group => group.remove());
  document.documentElement.classList.toggle('has-evidence', mountEvidence(rowMap, records, send) > 0);
  if (anchor) window.scrollBy(0, anchor.getBoundingClientRect().top - before);
};
window.papericoSelectEvidence = index => {
  for (const button of document.querySelectorAll('.evidence-link')) {
    button.setAttribute('aria-pressed', String(button.dataset.index === String(index)));
  }
};
function applyStyle(next) {
  style = next; const root = document.documentElement;
  window.papericoNativeAnnotations = Boolean(next.nativeAnnotations);
  root.classList.toggle('native-annotations',window.papericoNativeAnnotations);
  for (const [name,value] of Object.entries(next.colors ?? {})) root.style.setProperty(`--${name}`,value);
  root.style.setProperty('--reading-size',`${next.fontSize || 18}px`);
  root.style.setProperty('--outline-width',`${next.outlineWidth || 0}px`);
  const glassOpacity = Math.min(1,Math.max(0,next.glassOpacity ?? 0.85));
  root.style.setProperty('--reader-glass-opacity',glassOpacity);
  root.style.setProperty('--reader-inset-radius',`${Number(next.insetRadius) || 12}px`);
  root.style.setProperty('--node-primary-ink',glassOpacity > 0.45 ? 'var(--accent-foreground,#fff)' : 'var(--accent)');
  root.dataset.reduceTransparency = String(Boolean(next.reduceTransparency));
  const visible = Boolean(next.outlineWidth && !next.compact);
  if (outlineShown != null && outlineShown !== visible && !next.reduceMotion) {
    root.style.setProperty('--outline-animation-width',`${visible ? next.outlineWidth : lastOutlineWidth}px`);
    clearTimeout(outlineTransition); root.classList.add('outline-animating');
    outlineTransition = setTimeout(() => root.classList.remove('outline-animating'),280);
  }
  if (next.reduceMotion) { clearTimeout(outlineTransition); root.classList.remove('outline-animating'); }
  outlineShown = visible;
  if (visible) lastOutlineWidth = next.outlineWidth;
  root.classList.toggle('outline-hidden',!visible);
  root.style.colorScheme = next.dark ? 'dark' : 'light';
  root.dataset.theme = next.dark ? 'dark' : 'light';
  root.dataset.mode = next.mode || 'bilingual';
}
window.papericoAnnotations = next => { annotations = next; for (const [id,view] of annotationViews) view.update(next[id]); };
window.papericoOpenAnnotation = (id,field) => annotationViews.get(id)?.begin(field);
window.papericoClearAnnotationActions = () => { window.papericoReportAnnotationActions = null; send({type:'annotationActions',active:false}); };
window.addEventListener('scroll',() => window.papericoReportAnnotationActions?.(),true);
window.addEventListener('resize',() => window.papericoReportAnnotationActions?.());
window.papericoStyle = next => {
  // Keep the nearest paragraph in view when changing typography or language.
  const anchor = [...rowMap.values()].find(x => x.getBoundingClientRect().bottom > 70);
  const before = anchor?.getBoundingClientRect().top;
  applyStyle(next);
  if (anchor && before != null) window.scrollBy(0,anchor.getBoundingClientRect().top - before);
  scheduleProgress(); scheduleSelection();
};
function jump(id,centered = false) {
  const row = rowMap.get(id); if (!row) return;
  row.scrollIntoView({block:centered ? 'center':'start',behavior:'auto'});
  row.classList.remove('flash'); void row.offsetWidth; row.classList.add('flash');
  scheduleProgress(); send({type:'jump',blockId:id});
}
window.papericoJump = jump;
let scheduled = false, lastSent = 0;
function scheduleProgress() {
  if (scheduled) return; scheduled = true;
  requestAnimationFrame(() => {
    scheduled = false;
    if (performance.now() - lastSent < 90) { setTimeout(scheduleProgress,90); return; }
    lastSent = performance.now();
    const max = Math.max(0,document.documentElement.scrollHeight - innerHeight);
    const progress = max ? Math.min(100,Math.max(0,scrollY / max * 100)) : 0;
    const y = Math.min(180,innerHeight * .25);
    let active = '',distance = Infinity;
    for (const [id,row] of rowMap) {
      const d = Math.abs(row.getBoundingClientRect().top - y);
      if (d < distance) { distance = d; active = id; }
    }
    document.querySelector('.outline-node.active')?.classList.remove('active');
    rowMap.get(active)?.querySelector('.outline-node')?.classList.add('active');
    send({type:'progress',progress,blockId:active});
  });
}
window.addEventListener('scroll',scheduleProgress,{passive:true});
window.addEventListener('resize',scheduleProgress);
// The selection action is rendered by SwiftUI, so both document surfaces use
// the same system Liquid Glass button. Send viewport coordinates after every
// selection, scroll, resize and keyboard adjustment.
let selectionScheduled = false, pointerSelecting = false;
function scheduleSelection() {
  if (selectionScheduled) return;
  selectionScheduled = true;
  requestAnimationFrame(() => {
    selectionScheduled = false;
    if (pointerSelecting || bodyEditor.isActive()) { send({type:'selectionChanged'}); return; }
    const selection = window.getSelection();
    const text = selection?.toString().trim();
    if (document.activeElement?.matches('.node-editor,.body-inline-editor') || !text || !selection.rangeCount) { send({type:'selectionChanged'}); return; }
    const origin = selection.anchorNode?.parentElement?.closest('[data-block-id]');
    if (!origin) { send({type:'selectionChanged'}); return; }
    const rects = [...selection.getRangeAt(0).getClientRects()];
    const visible = rects.filter(rect => rect.bottom > 76 && rect.top < innerHeight && rect.right > 0 && rect.left < innerWidth);
    if (!visible.length) { send({type:'selectionChanged'}); return; }
    const rect = visible.at(-1);
    const x = Math.max(0,rect.left), y = Math.max(76,rect.top);
    send({type:'selectionChanged',blockId:origin.dataset.blockId,snippet:text.slice(0,6000),
          rect:{x,y,width:Math.max(1,Math.min(innerWidth,rect.right)-x),height:Math.max(1,Math.min(innerHeight,rect.bottom)-y)}});
  });
}
window.papericoClearSelection = () => { window.getSelection()?.removeAllRanges(); send({type:'selectionChanged'}); };
document.addEventListener('selectionchange',scheduleSelection);
// Selection changes during a drag must not expose a native button under the pointer.
document.addEventListener('pointerdown', event => {
  if (event.button !== 0) return;
  pointerSelecting = true;
  send({type:'selectionChanged'});
}, {capture:true});
window.addEventListener('pointerup', event => {
  if (event.button !== 0) return;
  pointerSelecting = false;
  scheduleSelection();
}, {capture:true});
for (const event of ['pointercancel','blur']) window.addEventListener(event, () => {
  pointerSelecting = false;
  window.getSelection()?.removeAllRanges();
  send({type:'selectionChanged'});
});
document.addEventListener('keyup',scheduleSelection);
window.addEventListener('scroll',scheduleSelection,{passive:true});
window.addEventListener('resize',scheduleSelection);
