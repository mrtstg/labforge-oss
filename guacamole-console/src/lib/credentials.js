/** @typedef {'username' | 'password'} CredentialField */

/**
 * Keep only the names requested by guacd. Credential values are sent directly
 * through argument streams and are never stored in connection settings.
 * @param {(name: string, value: string) => void} sendArgument
 * @param {(fields: CredentialField[]) => void} onRequired
 */
export function createCredentialPrompt(sendArgument, onRequired) {
  /** @type {CredentialField[]} */
  let required = [];
  return {
    /** @param {string[]} parameters */
    request(parameters) {
      if (parameters.some(name => !['username', 'password', 'domain'].includes(name))) {
        throw new Error('Сервер запросил неподдерживаемые параметры подключения.');
      }
      // A configured domain is already known to guacd and is not requested.
      // An unspecified domain remains empty for local Windows accounts.
      if (parameters.includes('domain')) sendArgument('domain', '');
      required = [...new Set(parameters)].filter(
        /** @returns {name is CredentialField} */
        name => name === 'username' || name === 'password');
      onRequired([...required]);
    },
    /** @param {string} username @param {string} password */
    submit(username, password) {
      if (!required.length) throw new Error('Запрос учётных данных уже закрыт.');
      const values = { username: username.trim(), password };
      for (const name of required) {
        if (!values[name]) throw new Error('Заполните запрошенные поля.');
      }
      for (const name of required) sendArgument(name, values[name]);
      required = [];
      onRequired([]);
    },
    clear() {
      required = [];
      onRequired([]);
    },
  };
}
