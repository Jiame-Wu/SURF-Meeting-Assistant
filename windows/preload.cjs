'use strict';
const {contextBridge, ipcRenderer} = require('electron');
const invoke = name => (...args) => ipcRenderer.invoke(name, ...args);
contextBridge.exposeInMainWorld('surf', {
  bootstrap:invoke('bootstrap'), settings:invoke('settings'), armCapture:invoke('arm-capture'), start:invoke('start'), stop:invoke('stop'),
  question:invoke('question'), latest:invoke('latest'), flush:invoke('flush'), demo:invoke('demo'), clear:invoke('clear'),
  pin:invoke('pin'), copy:invoke('copy'), export:invoke('export'), showCard:invoke('show-card'),
  pickDocuments:invoke('pick-documents'),addDocument:invoke('add-document'),editDocument:invoke('edit-document'),removeDocument:invoke('remove-document'),previewDocument:invoke('preview-document'),libraryMode:invoke('library-mode'),restoreDocuments:invoke('restore-documents'),
  audio:(packet) => ipcRenderer.send('audio', packet),
  onState:(callback) => { const listener = (_, state) => callback(state); ipcRenderer.on('state', listener); return () => ipcRenderer.removeListener('state', listener); },
  onStopCapture:(callback) => { const listener = () => callback(); ipcRenderer.on('stop-capture', listener); return () => ipcRenderer.removeListener('stop-capture', listener); }
});
