import './app.css';
import App from './App.svelte';

const target = document.getElementById('app');
if (!target) throw new Error('Console requires an element with id="app".');
new App({ target, props: { connectionName: target.dataset.connectionName || '' } });
