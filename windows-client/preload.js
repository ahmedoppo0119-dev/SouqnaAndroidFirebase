const { contextBridge } = require("electron");
contextBridge.exposeInMainWorld("SouqnaAndroid", Object.freeze({
  // Android Firebase Messaging is not available in this Windows build.
  getFcmToken: () => "",
  setNotificationPreference: (type, enabled) => {
    const allowed = ["orders", "promotions", "account", "new_items"];
    if (!allowed.includes(type)) return false;
    try {
      localStorage.setItem("souqna_notification_" + type, enabled ? "true" : "false");
      return true;
    } catch (_) { return false; }
  }
}));
