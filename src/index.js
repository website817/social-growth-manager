export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (url.pathname === "/api/health") {
      return Response.json({
        success: true,
        application: "Social Growth Manager Pro",
        status: "online"
      });
    }

    return env.ASSETS.fetch(request);
  }
};
