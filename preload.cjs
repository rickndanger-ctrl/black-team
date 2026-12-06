'use strict';
const {contextBridge,ipcRenderer}=require('electron');
const actions=new Set(['setup-help','installed-discover','hermes-inspect','phone-setup','phone-off','integrations-save','harness-connect','harness-launch','server-discover','model-inspect','status','setup-save','models-find','models-add','models-ignore','model-switch','model-forget','runtime-start','runtime-stop','phone-save','phone-detect','phone-command','phone-connect','phone-disconnect','open-data','cloud-discover','cloud-save','project-cloud','agents-status','agent-signin','agent-update','vision-install','vision-cancel','starter-list','starter-install','starter-cancel','optimize-start','optimize-cancel','setup-plan','setup-apply','setup-dismiss','setup-cancel','models-recommend','models-search','models-repo','model-get','model-get-stop','hermes-abilities','hermes-abilities-save','hermes-key-save']);
const clusterGuest = Object.freeze({
  status: () => ipcRenderer.invoke('black-team:cluster-guest', 'status'),
  discover: () => ipcRenderer.invoke('black-team:cluster-guest', 'discover'),
  pair: (id, code, sshTarget) => ipcRenderer.invoke('black-team:cluster-guest', 'pair', { id, code, ...(sshTarget ? { sshTarget } : {}) }),
  setLending: enabled => ipcRenderer.invoke('black-team:cluster-guest', 'set-lending', { enabled }),
  setBudget: budgetMiB => ipcRenderer.invoke('black-team:cluster-guest', 'set-budget', { budgetMiB }),
});
contextBridge.exposeInMainWorld('blackTeam',Object.freeze({
  clusterGuest,
  request(action,data={}){if(!actions.has(action))return Promise.reject(new Error('Unsupported desktop action.'));return ipcRenderer.invoke('black-team:request',action,data);},
  pick(kind){if(!['model','runtime','workspace','executable','hermes-source','board-folder','repo-folder'].includes(kind))return Promise.reject(new Error('Unsupported chooser.'));return ipcRenderer.invoke('black-team:pick',kind);},
}));
