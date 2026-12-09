'use strict';
// Render temporary deny-write rules for review/rehearsal, never deploy here.
// Single-user ELP: deny ALL client writes during the freeze; reads unchanged.
// Admin SDK, IAM, signed URLs and callable services bypass these rules.
function freezeRules({firestore,storage}){
  const rewrite=(source,names,expected)=>{
    let count=0;
    const rules=source.replace(/function (canWriteOwner|canWriteLearning)\(([^)]*)\)\s*\{[^{}]*\}/g,(match,name,args)=>{
      if(!names.includes(name))return match;
      count++;return 'function '+name+'('+args+') { return false; }';
    });
    if(count!==expected)throw new Error('Unexpected rule layout; manual review required.');
    // All current write grants either deny explicitly or depend on rewritten functions.
    const grants=[...rules.matchAll(/allow\s+([^:]+):\s*if\s+([\s\S]*?);/g)];
    for(const [,ops,condition] of grants){
      if(ops.split(',').some(op=>['create','update','delete','write'].includes(op.trim()))&&
        !/^false$/.test(condition.trim())&&! /^(?:objectId == 'current' && )?canWrite(?:Owner|Learning)\(/.test(condition.trim()))
        throw new Error('Unrecognized write grant; manual review required.');
    }
    return rules;
  };
  return {firestore:rewrite(firestore,['canWriteOwner'],1),storage:rewrite(storage,['canWriteOwner','canWriteLearning'],3)};
}
module.exports={freezeRules};
