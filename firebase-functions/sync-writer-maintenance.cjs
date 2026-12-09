'use strict';
// Deployment-time gate. Does not prove that an older revision or an
// already-running request has drained; that is an external cutover gate.
function createWriterMaintenance({isFrozen,HttpsError}){
  function frozen(){
    const value=isFrozen();
    if(typeof value!=='boolean')throw new Error('Invalid writer maintenance configuration.');
    return value;
  }
  function callable(handler){
    return async request=>{
      if(frozen())throw new HttpsError('unavailable','ELP sync maintenance; retry after release.');
      return handler(request);
    };
  }
  function scheduled(handler){
    return async event=>frozen()?{status:'maintenance_frozen'}:handler(event);
  }
  return {callable,scheduled,frozen};
}
module.exports={createWriterMaintenance};
