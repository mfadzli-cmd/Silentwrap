//! One https GET, without following redirects.
//!
//! On Windows this is WinHTTP, so Silentwrap uses the proxy and the trusted
//! certificates that Windows is set up with, and gets a separate error code for
//! each kind of failure. Elsewhere (only for developing Silentwrap) it is ureq.

use std::io;

pub struct Response {
    pub status: u16,
    pub location: Option<String>,
}

#[derive(Debug)]
pub enum Failure {
    NameNotFound(u32),
    CannotConnect(u32),
    Certificate(u32),
    Other(String),
    /// The file couldn't be written.
    Write(io::Error),
}

/// Receives the body in pieces. The second value is the full size, if known.
pub type Sink<'a> = dyn FnMut(&[u8], Option<u64>) -> io::Result<()> + 'a;

#[cfg(windows)]
pub use windows::get;

#[cfg(not(windows))]
pub use other::get;

#[cfg(windows)]
mod windows {
    use std::ffi::c_void;
    use std::ptr::{null, null_mut};

    use windows_sys::Win32::Foundation::GetLastError;
    use windows_sys::Win32::Networking::WinHttp::*;

    use super::{Failure, Response, Sink};

    struct Handle(*mut c_void);

    impl Handle {
        fn new(raw: *mut c_void) -> Result<Self, Failure> {
            if raw.is_null() {
                Err(last_error())
            } else {
                Ok(Self(raw))
            }
        }
    }

    impl Drop for Handle {
        fn drop(&mut self) {
            // SAFETY: the handle came from WinHTTP and is closed once.
            unsafe { WinHttpCloseHandle(self.0) };
        }
    }

    /// `host` has no port; `path` starts with a slash and includes the query.
    pub fn get(host: &str, path: &str, sink: &mut Sink) -> Result<Response, Failure> {
        let agent = wide(concat!("Silentwrap/", env!("CARGO_PKG_VERSION")));
        let (host, path) = (wide(host), wide(path));

        // SAFETY: every string is null-terminated and outlives the calls, every
        // buffer is passed with its real size, and the handles close in reverse
        // order when they go out of scope.
        unsafe {
            let session = Handle::new(WinHttpOpen(
                agent.as_ptr(),
                WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                null(),
                null(),
                0,
            ))?;
            check(WinHttpSetTimeouts(
                session.0, 15_000, 15_000, 30_000, 60_000,
            ))?;
            let connection = Handle::new(WinHttpConnect(session.0, host.as_ptr(), 443, 0))?;
            let request = Handle::new(WinHttpOpenRequest(
                connection.0,
                wide("GET").as_ptr(),
                path.as_ptr(),
                null(),
                null(),
                null(),
                WINHTTP_FLAG_SECURE,
            ))?;
            let policy = WINHTTP_OPTION_REDIRECT_POLICY_NEVER;
            check(WinHttpSetOption(
                request.0,
                WINHTTP_OPTION_REDIRECT_POLICY,
                (&raw const policy).cast(),
                size_of_val(&policy) as u32,
            ))?;
            check(WinHttpSendRequest(request.0, null(), 0, null(), 0, 0, 0))?;
            check(WinHttpReceiveResponse(request.0, null_mut()))?;

            let status = header(request.0, WINHTTP_QUERY_STATUS_CODE)
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| Failure::Other("the answer had no status".into()))?;
            if status == 200 {
                let size =
                    header(request.0, WINHTTP_QUERY_CONTENT_LENGTH).and_then(|s| s.parse().ok());
                let mut buffer = vec![0u8; 64 * 1024];
                loop {
                    let mut read = 0u32;
                    check(WinHttpReadData(
                        request.0,
                        buffer.as_mut_ptr().cast(),
                        buffer.len() as u32,
                        &mut read,
                    ))?;
                    if read == 0 {
                        break;
                    }
                    sink(&buffer[..read as usize], size).map_err(Failure::Write)?;
                }
            }
            Ok(Response {
                status,
                location: header(request.0, WINHTTP_QUERY_LOCATION),
            })
        }
    }

    /// SAFETY: `request` must be a request handle that has received a response.
    unsafe fn header(request: *mut c_void, which: u32) -> Option<String> {
        let mut bytes = 0u32;
        // The first call only asks how much room the text needs.
        unsafe {
            WinHttpQueryHeaders(request, which, null(), null_mut(), &mut bytes, null_mut());
        }
        if bytes == 0 {
            return None;
        }
        let mut text = vec![0u16; bytes as usize / 2 + 1];
        let ok = unsafe {
            WinHttpQueryHeaders(
                request,
                which,
                null(),
                text.as_mut_ptr().cast(),
                &mut bytes,
                null_mut(),
            )
        };
        (ok != 0).then(|| String::from_utf16_lossy(&text[..bytes as usize / 2]))
    }

    fn check(ok: i32) -> Result<(), Failure> {
        if ok == 0 { Err(last_error()) } else { Ok(()) }
    }

    fn last_error() -> Failure {
        // SAFETY: always safe to call.
        let code = unsafe { GetLastError() };
        match code {
            ERROR_WINHTTP_NAME_NOT_RESOLVED => Failure::NameNotFound(code),
            ERROR_WINHTTP_CANNOT_CONNECT
            | ERROR_WINHTTP_TIMEOUT
            | ERROR_WINHTTP_CONNECTION_ERROR => Failure::CannotConnect(code),
            ERROR_WINHTTP_SECURE_FAILURE
            | ERROR_WINHTTP_SECURE_FAILURE_PROXY
            | ERROR_WINHTTP_SECURE_CHANNEL_ERROR
            | ERROR_WINHTTP_SECURE_INVALID_CA
            | ERROR_WINHTTP_SECURE_INVALID_CERT => Failure::Certificate(code),
            _ => Failure::Other(format!("Windows error {code}")),
        }
    }

    fn wide(text: &str) -> Vec<u16> {
        text.encode_utf16().chain([0]).collect()
    }
}

#[cfg(not(windows))]
mod other {
    use std::io::Read;

    use super::{Failure, Response, Sink};

    pub fn get(host: &str, path: &str, sink: &mut Sink) -> Result<Response, Failure> {
        let agent = ureq::Agent::config_builder()
            .http_status_as_error(false)
            .max_redirects(0)
            .tls_config(
                ureq::tls::TlsConfig::builder()
                    .root_certs(ureq::tls::RootCerts::PlatformVerifier)
                    .build(),
            )
            .build()
            .new_agent();
        let mut answer =
            agent
                .get(format!("https://{host}{path}"))
                .call()
                .map_err(|e| match e {
                    ureq::Error::HostNotFound => Failure::NameNotFound(0),
                    ureq::Error::Io(_)
                    | ureq::Error::ConnectionFailed
                    | ureq::Error::Timeout(_)
                    | ureq::Error::ConnectProxyFailed(_) => Failure::CannotConnect(0),
                    ureq::Error::Tls(_) | ureq::Error::Rustls(_) => Failure::Certificate(0),
                    e => Failure::Other(e.to_string()),
                })?;

        let status = answer.status().as_u16();
        let header = |name: &str| {
            answer
                .headers()
                .get(name)
                .and_then(|v| v.to_str().ok())
                .map(str::to_owned)
        };
        let location = header("location");
        let size = header("content-length").and_then(|s| s.parse().ok());
        if status == 200 {
            let mut body = answer.body_mut().as_reader();
            let mut buffer = vec![0u8; 64 * 1024];
            loop {
                let read = body
                    .read(&mut buffer)
                    .map_err(|e| Failure::Other(e.to_string()))?;
                if read == 0 {
                    break;
                }
                sink(&buffer[..read], size).map_err(Failure::Write)?;
            }
        }
        Ok(Response { status, location })
    }
}
