import test from 'node:test';
import assert from 'node:assert/strict';
import {mountEvidence} from './evidence.mjs';

test('evidence anchors use all real rows, deduplicate repeated references and dispatch scoped IDs', () => {
  const make = () => ({dataset:{},children:[],append(node){this.children.push(node)},
    addEventListener(name,handler){this[name]=handler},setAttribute(name,value){this[name]=value}});
  globalThis.document = {createElement:make};
  const left = make(), right = make();
  const rows = new Map([['a',{dataset:{blockId:'a'},querySelector:()=>left}],
    ['b',{dataset:{blockId:'b'},querySelector:()=>right}]]);
  const data = [{kind:'reaction',label:'反应 1',title:'C-N coupling',document:'main',item:'x',blocks:['a','b','a','missing']},
    {kind:'molecule',label:'<i>A1</i>',title:'A1',document:'main',item:'m',blocks:['a']}];
  const messages = [];
  assert.equal(mountEvidence(rows,data,value=>messages.push(value)),2);
  assert.equal(left.children[0].children.length,2);
  assert.equal(left.children[0].children[1].textContent,'<i>A1</i>');
  right.children[0].children[0].click();
  assert.deepEqual(messages,[{type:'evidence',blockId:'b',kind:'reaction',document:'main',item:'x'}]);
});
