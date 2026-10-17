<script lang="ts">
  import RFB from "@novnc/novnc/lib/rfb"
  import { onMount } from "svelte";
  import { createPasteController, MAX_PASTE_LENGTH } from "./paste.js";

  let rfb: RFB | null = null
  let paste: ReturnType<typeof createPasteController> | null = null
  let connected = false
  let pasteBusy = false
  let pasteError = ''
  let quality: number = 6
  let parent: HTMLElement;

  export let desktopCallback: (e: CustomEvent<{ name: string }>) => void;
  export let connectCallback: (state: boolean) => void
  export let url: string;
  export let onConnectCallback: () => Promise<void> = async () => {}
  export let onDisconnectCallback: () => Promise<void> = async () => {}

  onMount(() => {
    let active = true
    rfb = new RFB(parent, url)
    const connection = rfb
    const controller = createPasteController(connection, {
      onBusy: (busy) => {
        if (!active) return
        pasteBusy = busy
        if (busy) pasteError = ''
      },
      onError: (error) => {
        if (active) pasteError = error instanceof Error ? error.message : 'Не удалось вставить текст.'
      },
    })
    paste = controller
    rfb.compressionLevel = 5
    rfb.qualityLevel = quality
    rfb.viewOnly = false
    rfb.dragViewport = false
    rfb.clipViewport = false
    rfb.scaleViewport = true

    const handleDesktopName = (event: CustomEvent<{ name: string }>) => {
      if (active) desktopCallback(event)
    }
    const handleConnect = () => {
      if (!active) return
      connected = true
      controller.setConnected(true)
      connectCallback(true)
      void onConnectCallback()
    }
    const handleDisconnect = () => {
      if (!active) return
      connected = false
      controller.setConnected(false)
      connectCallback(false)
      void onDisconnectCallback()
    }

    rfb.addEventListener("desktopname", handleDesktopName)
    rfb.addEventListener("connect", handleConnect)
    rfb.addEventListener("disconnect", handleDisconnect)

    return () => {
      if (rfb != null) {
        // A keyed reconnect destroys the previous RFB instance. Mark it
        // inactive before disconnecting so its cleanup event cannot schedule
        // another reconnect on top of the new connection attempt.
        active = false
        controller.dispose()
        connected = false
        connection.removeEventListener("desktopname", handleDesktopName)
        connection.removeEventListener("connect", handleConnect)
        connection.removeEventListener("disconnect", handleDisconnect)
        connection.disconnect()
        rfb = null
        paste = null
      }
    }
  })

  const sendCAD = () => {
    if (connected && !pasteBusy && rfb != null) {
      rfb.sendCtrlAltDel()
    }
  }

  const sendBuffer = () => {
    void paste?.run(() => clipboard)
  }

  const sendFromClipboard = () => {
    void paste?.run(() => navigator.clipboard.readText())
  }

  let clipboard = ''
</script>

<div>
  <div class="flex flex-row items-center w-full">
    <button class="button" disabled={!connected || pasteBusy} on:click={sendCAD}> Ctrl + Alt + Del </button>
    <input class="input" maxlength={MAX_PASTE_LENGTH} type="text" bind:value={clipboard}>
    <button class="button" disabled={!connected || pasteBusy} on:click={sendBuffer}> Вставить </button>
    <button class="button" disabled={!connected || pasteBusy} on:click={sendFromClipboard}> Вставить из буфера </button>
  </div>
  {#if pasteError}
    <p role="alert">{pasteError}</p>
  {/if}
  <div class="vnc-screen-container" bind:this={parent}></div>
</div>
