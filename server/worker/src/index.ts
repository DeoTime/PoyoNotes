// Passes every request on to the notes server over a private Workers VPC service. It knows no secret: the server checks who is asking.

interface Env {
  VPC_SERVICE: { fetch(input: string, init: RequestInit): Promise<Response> }
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url)
    // The service decides where this goes. Plain HTTP, because the tunnel is what is encrypted.
    url.protocol = 'http:'
    const headers = new Headers(request.headers)
    // Always written over, so that a caller can't choose the address that wrong codes are counted against.
    headers.delete('X-Notes-Address')
    const address = request.headers.get('CF-Connecting-IP')
    if (address) headers.set('X-Notes-Address', address)
    try {
      // The bodies stream through. `duplex` is for Node, where the tests run.
      return await env.VPC_SERVICE.fetch(url.href, { method: request.method, headers, body: request.body, redirect: 'manual', duplex: 'half' } as RequestInit)
    } catch {
      return Response.json({ error: 'unreachable', message: 'The notes server can’t be reached right now.' }, { status: 503, headers: { 'Retry-After': '30', 'Cache-Control': 'no-store' } })
    }
  },
}
