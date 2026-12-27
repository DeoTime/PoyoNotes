/** An answer that isn't a success. The message is for a person and never repeats what was sent. */
export class HttpError extends Error {
  readonly status: number
  readonly code: string
  readonly extra: Record<string, unknown>
  readonly headers: Record<string, string>

  constructor(status: number, code: string, message: string, extra: Record<string, unknown> = {}, headers: Record<string, string> = {}) {
    super(message)
    this.status = status
    this.code = code
    this.extra = extra
    this.headers = headers
  }
}

export const invalid = (message: string) => new HttpError(400, 'invalid', message)
export const notFound = (message = 'There is nothing here.') => new HttpError(404, 'not_found', message)
export const full = () => new HttpError(507, 'full', 'The server has no room left.')
