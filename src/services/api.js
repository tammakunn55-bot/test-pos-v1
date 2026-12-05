/* Single gateway for database table and RPC requests.
   Feature code should use POSApi rather than calling the Supabase client directly. */
(() => {
  let client = null;
  const requireClient = () => {
    if (!client) throw new Error("Database API has not been initialized");
    return client;
  };
  window.POSApi = Object.freeze({
    bind(supabaseClient) {
      if (!supabaseClient) throw new Error("Supabase client is required");
      client = supabaseClient;
    },
    from(tableName) {
      if (typeof tableName !== "string" || !/^[a-z_][a-z0-9_]*$/i.test(tableName)) {
        throw new TypeError("Invalid table name");
      }
      return requireClient().from(tableName);
    },
    rpc(functionName, args = {}) {
      if (typeof functionName !== "string" || !/^[a-z_][a-z0-9_]*$/i.test(functionName)) {
        throw new TypeError("Invalid RPC function name");
      }
      return requireClient().rpc(functionName, args);
    },
    auth() { return requireClient().auth; },
    storage(bucketName) { return requireClient().storage.from(bucketName); }
  });
})();
