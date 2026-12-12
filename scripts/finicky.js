const godsView = "io.github.yagyesh-bobde.godsview";

export default {
  defaultBrowser: "Google Chrome",
  rewrite: [
    {
      match: (url, { opener }) =>
        opener?.bundleId !== godsView &&
        url.protocol === "https:" &&
        ["github.com", "www.github.com"].includes(url.host) &&
        !url.username && !url.password &&
        /^\/[\w.-]+\/[\w.-]+\/pull\/[1-9]\d*(?:\/|$)/.test(url.pathname),
      url: (url) => "godsview:" + url.href.slice("https:".length),
    },
  ],
  handlers: [
    {
      match: (url) => url.protocol === "godsview:",
      browser: { name: godsView, appType: "bundleId" },
    },
  ],
};
