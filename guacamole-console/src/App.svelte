<script lang="ts">
  import { onMount } from 'svelte';
  import { getConsoleLocation } from './lib/console-location.js';
  import { createSession } from './lib/session';
  import { MAX_CLIPBOARD_LENGTH } from './lib/input.js';
  import type { CredentialField } from './lib/credentials.js';

  export let connectionName = '';

  const connection = getConsoleLocation(document.URL);
  let host: HTMLDivElement;
  let session: ReturnType<typeof createSession> | null = null;
  let connected = false;
  let state = 'Подключение…';
  let desktopName = '';
  let error = '';
  let clipboard = '';
  let notice = '';
  let noticeTimer: ReturnType<typeof setTimeout> | undefined;
  let busy = false;
  let mounted = false;
  let controlsHidden = true;
  let requiredCredentials: CredentialField[] = [];
  let username = '';
  let password = '';

  function showNotice(message: string) {
    clearTimeout(noticeTimer);
    notice = message;
    noticeTimer = message ? setTimeout(() => {
      notice = '';
      noticeTimer = undefined;
    }, 5000) : undefined;
  }

  function connect() {
    session?.dispose();
    session = null;
    connected = false;
    error = '';
    showNotice('');
    state = 'Подключение…';
    desktopName = '';
    requiredCredentials = [];
    username = '';
    password = '';
    if (!connection || !mounted) return;
    session = createSession(host, connection, {
      onState: (value, label) => { connected = value; state = label; },
      onError: message => { error = message; },
      onName: name => { desktopName = name; },
      onClipboard: text => { clipboard = text; showNotice('Получен удалённый буфер обмена.'); },
      onCredentialsRequired: fields => {
        requiredCredentials = fields;
        username = '';
        password = '';
      },
    });
  }

  onMount(() => {
    mounted = true;
    connect();
    return () => {
      mounted = false;
      showNotice('');
      session?.dispose();
      session = null;
    };
  });

  function focusCredentialField(node: HTMLInputElement) {
    if (node.name === requiredCredentials[0]) node.focus();
  }

  function provideCredentials() {
    if (!session) return;
    error = '';
    try {
      session.provideCredentials(username, password);
    } catch (cause) {
      error = cause instanceof Error ? cause.message : 'Не удалось передать учётные данные.';
    } finally {
      password = '';
    }
  }

  function cancelCredentials() {
    session?.dispose();
    session = null;
    connected = false;
    state = 'Отключено';
    requiredCredentials = [];
    username = '';
    password = '';
  }

  async function clipboardAction(action: 'type' | 'read' | 'send') {
    if (busy) return;
    busy = true;
    error = '';
    showNotice('');
    const currentSession = session;
    try {
      if (action === 'read') {
        if (!navigator.clipboard?.readText) throw new Error('Чтение буфера недоступно. Вставьте текст в поле вручную.');
        const text = await navigator.clipboard.readText();
        if (!mounted || session !== currentSession) return;
        if (text.length > MAX_CLIPBOARD_LENGTH) throw new Error('Буфер ограничен 64 КБ текста.');
        clipboard = text;
        await currentSession?.typeText(text);
      } else if (action === 'type') {
        await currentSession?.typeText(clipboard);
      } else if (action === 'send') {
        currentSession?.setClipboard(clipboard);
        showNotice('Для вставки нажмите Ctrl+V. В терминале попробуйте Ctrl+Shift+V или Shift+Insert.');
      }
    } catch (cause) {
      if (mounted && session === currentSession) error = cause instanceof Error ? cause.message : 'Не удалось выполнить операцию с буфером.';
    } finally {
      if (mounted) busy = false;
    }
  }
</script>

<svelte:head>
  <title>{connectionName || desktopName || 'Консоль подключения'}</title>
</svelte:head>

<main class="guacamole-console">
  {#if connection}
    <header class="console-heading">
      <h3 class="text-xl font-semibold">
        {connectionName || desktopName || 'Консоль подключения'} — <span role="status">{requiredCredentials.length ? 'Требуются учётные данные' : state}</span>
      </h3>
      <div class="buttons mb-0">
        <button class="button" aria-expanded={!controlsHidden} aria-controls="console-controls" on:click={() => controlsHidden = !controlsHidden}>
          {controlsHidden ? 'Показать панель' : 'Скрыть панель'}
        </button>
        <button class="button" disabled={busy} on:click={connect}>Переподключиться</button>
      </div>
    </header>
    <section class="console-controls" id="console-controls" hidden={controlsHidden} aria-label="Управление удалённой консолью">
      <div class="console-toolbar">
        <button class="button" disabled={!connected || busy} on:click={() => session?.chord([0xffe3, 0xffe9, 0xffff])}>Ctrl + Alt + Del</button>
        <label class="is-sr-only" for="clipboard">Текст / буфер обмена</label>
        <textarea class="textarea clipboard-input" id="clipboard" rows="1" maxlength={MAX_CLIPBOARD_LENGTH} bind:value={clipboard} placeholder="Введите или вставьте текст"></textarea>
        <button class="button" disabled={!connected || busy || !clipboard} on:click={() => clipboardAction('type')}>Вставить текст</button>
        <button class="button" disabled={!connected || busy} on:click={() => clipboardAction('read')}>Вставить из буфера</button>
      </div>
      <div class="console-toolbar">
        <button class="button" disabled={!connected || busy} on:click={() => session?.chord([0xffe9, 0xff09])}>Alt + Tab</button>
        <button class="button" disabled={!connected || busy} on:click={() => session?.chord([0xff1b])}>Esc</button>
        <button class="button" disabled={!connected || busy} on:click={() => session?.chord([0xffe3, 0x76])}>Ctrl + V</button>
        <button class="button" disabled={!connected || busy} on:click={() => session?.chord([0xffe3, 0xffe1, 0x56])}>Ctrl + Shift + V</button>
        <button class="button" disabled={!connected || busy} on:click={() => session?.chord([0xffe1, 0xff63])}>Shift + Insert</button>
        <button class="button" disabled={!connected || busy} on:click={() => clipboardAction('send')}>В удалённый буфер</button>
      </div>
      <p class="help">Вставка клавишами — до 1000 символов. Для ввода с клавиатуры нажмите на экран консоли.</p>
      {#if busy}<p role="status">Обработка текста…</p>{/if}
      {#if notice}<p role="status">{notice}</p>{/if}
    </section>
    {#if error}<p class="has-text-danger" role="alert">{error}</p>{/if}
    {#if requiredCredentials.length}
      <div class="modal is-active" role="dialog" aria-modal="true" aria-labelledby="credentials-title">
        <div class="modal-background"></div>
        <div class="modal-card">
          <header class="modal-card-head">
            <p class="modal-card-title" id="credentials-title">Вход на удалённый сервер</p>
            <button class="delete" aria-label="Отмена" on:click={cancelCredentials}></button>
          </header>
          <section class="modal-card-body">
            <form id="credentials-form" on:submit|preventDefault={provideCredentials}>
              {#if requiredCredentials.includes('username')}
                <div class="field">
                  <label class="label" for="rdp-username">Имя пользователя</label>
                  <div class="control">
                    <input class="input" id="rdp-username" name="username" autocomplete="off" bind:value={username} required use:focusCredentialField />
                  </div>
                </div>
              {/if}
              {#if requiredCredentials.includes('password')}
                <div class="field">
                  <label class="label" for="rdp-password">Пароль</label>
                  <div class="control">
                    <input class="input" id="rdp-password" name="password" type="password" autocomplete="off" bind:value={password} required use:focusCredentialField />
                  </div>
                </div>
              {/if}
              <p class="help">Данные используются только для текущего подключения и не сохраняются. Домен берётся из настроек подключения.</p>
              {#if error}<p class="has-text-danger" role="alert">{error}</p>{/if}
            </form>
          </section>
          <footer class="modal-card-foot">
            <button class="button is-success" type="submit" form="credentials-form">Войти</button>
            <button class="button" on:click={cancelCredentials}>Отмена</button>
          </footer>
        </div>
      </div>
    {/if}
    <div class="console-viewport" bind:this={host}></div>
  {:else}
    <h1 class="title is-4">Некорректный адрес подключения</h1>
    <p>Откройте страницу вида <code>/connection/43/console</code>.</p>
  {/if}
</main>
