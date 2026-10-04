<script lang="ts">
  import NoVnc from "./lib/NoVNC.svelte";
  import { getConsoleLocation } from "./lib/console-location.js";

  const connection = getConsoleLocation(document.URL);
</script>

{#if connection != null}
  <NoVnc
    url={connection.url}
    showConnectionState={!connection.isFull}
  />
{/if}
