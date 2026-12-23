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

/// Gets files over https.
#[derive(Default)]
pub struct Client {
    /// "host:port" of a proxy to use in place of the system's. Only tests set it.
    proxy: Option<String>,
}

/// Receives the body in pieces. The second value is the full size, if known.
pub type Sink<'a> = dyn FnMut(&[u8], Option<u64>) -> io::Result<()> + 'a;

impl Client {
    /// `host` has no port; `path` starts with a slash and includes the query.
    /// Without a `sink`, the body isn't read.
    pub fn get(
        &self,
        host: &str,
        path: &str,
        sink: Option<&mut Sink>,
    ) -> Result<Response, Failure> {
        #[cfg(windows)]
        return windows::get(self.proxy.as_deref(), host, path, sink);
        #[cfg(not(windows))]
        return other::get(self.proxy.as_deref(), host, path, sink);
    }
}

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

    pub fn get(
        proxy: Option<&str>,
        host: &str,
        path: &str,
        sink: Option<&mut Sink>,
    ) -> Result<Response, Failure> {
        let agent = wide(concat!("Silentwrap/", env!("CARGO_PKG_VERSION")));
        let proxy = proxy.map(wide);
        let (host, path) = (wide(host), wide(path));

        // SAFETY: every string is null-terminated and outlives the calls, every
        // buffer is passed with its real size, and the handles close in reverse
        // order when they go out of scope.
        unsafe {
            let session = Handle::new(WinHttpOpen(
                agent.as_ptr(),
                match proxy {
                    Some(_) => WINHTTP_ACCESS_TYPE_NAMED_PROXY,
                    None => WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                },
                proxy.as_ref().map_or(null(), |p| p.as_ptr()),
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
            check(set_option(
                request.0,
                WINHTTP_OPTION_REDIRECT_POLICY,
                WINHTTP_OPTION_REDIRECT_POLICY_NEVER,
            ))?;
            // Lets the company proxy, and no website, know who is signed in to
            // Windows. Older versions of Windows don't have this setting; they
            // report a proxy that needs a sign-in like any other.
            set_option(
                request.0,
                WINHTTP_OPTION_AUTOLOGON_POLICY,
                WINHTTP_AUTOLOGON_SECURITY_LEVEL_PROXY_ONLY,
            );

            let mut status = send(request.0)?;
            if status == 407 && use_windows_account(request.0) {
                status = send(request.0)?;
            }
            if status == 200
                && let Some(sink) = sink
            {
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

    /// Sends the request and returns the answer's status.
    ///
    /// SAFETY: `request` must be an open request handle.
    unsafe fn send(request: *mut c_void) -> Result<u16, Failure> {
        // Signing in to a proxy can take a few rounds.
        for _ in 0..5 {
            let ok = unsafe {
                WinHttpSendRequest(request, null(), 0, null(), 0, 0, 0) != 0
                    && WinHttpReceiveResponse(request, null_mut()) != 0
            };
            if ok {
                return unsafe { header(request, WINHTTP_QUERY_STATUS_CODE) }
                    .and_then(|s| s.parse().ok())
                    .ok_or_else(|| Failure::Other("the answer had no status".into()));
            }
            // SAFETY: always safe to call.
            if unsafe { GetLastError() } != ERROR_WINHTTP_RESEND_REQUEST {
                return Err(last_error());
            }
        }
        Err(Failure::Other("the proxy sign-in didn't finish".into()))
    }

    /// Offers the signed-in Windows account to the proxy that just answered 407.
    /// Returns false if the proxy only takes a typed user name and password.
    ///
    /// SAFETY: `request` must be a request handle that has received a response.
    unsafe fn use_windows_account(request: *mut c_void) -> bool {
        let (mut supported, mut first, mut target) = (0u32, 0u32, 0u32);
        unsafe {
            if WinHttpQueryAuthSchemes(request, &mut supported, &mut first, &mut target) == 0
                || target != WINHTTP_AUTH_TARGET_PROXY
            {
                return false;
            }
            let scheme = [WINHTTP_AUTH_SCHEME_NEGOTIATE, WINHTTP_AUTH_SCHEME_NTLM]
                .into_iter()
                .find(|scheme| supported & scheme != 0);
            // No name and no password means the current Windows account.
            scheme.is_some_and(|scheme| {
                WinHttpSetCredentials(request, target, scheme, null(), null(), null_mut()) != 0
            })
        }
    }

    /// SAFETY: `handle` must be an open WinHTTP handle.
    unsafe fn set_option(handle: *mut c_void, option: u32, value: u32) -> i32 {
        unsafe {
            WinHttpSetOption(
                handle,
                option,
                (&raw const value).cast(),
                size_of_val(&value) as u32,
            )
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
            | ERROR_WINHTTP_CONNECTION_ERROR
            // A proxy or firewall hung up, or answered with something that isn't HTTP.
            | ERROR_WINHTTP_INVALID_SERVER_RESPONSE => Failure::CannotConnect(code),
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
    use std::io::{self, Read};
    use std::time::Duration;

    use super::{Failure, Response, Sink};

    pub fn get(
        proxy: Option<&str>,
        host: &str,
        path: &str,
        sink: Option<&mut Sink>,
    ) -> Result<Response, Failure> {
        let mut config = ureq::Agent::config_builder()
            .http_status_as_error(false)
            .max_redirects(0)
            .timeout_connect(Some(Duration::from_secs(15)))
            .tls_config(
                ureq::tls::TlsConfig::builder()
                    .root_certs(ureq::tls::RootCerts::PlatformVerifier)
                    .build(),
            );
        if let Some(proxy) = proxy {
            let proxy = ureq::Proxy::new(&format!("http://{proxy}"))
                .map_err(|e| Failure::Other(e.to_string()))?;
            config = config.proxy(Some(proxy));
        }
        let agent = config.build().new_agent();
        let mut answer = match agent.get(format!("https://{host}{path}")).call() {
            Ok(answer) => answer,
            Err(ureq::Error::ConnectProxyFailed(reason)) => {
                // "proxy server responded 407/407"
                return match reason.rsplit('/').next().and_then(|s| s.parse().ok()) {
                    Some(status) => Ok(Response {
                        status,
                        location: None,
                    }),
                    None => Err(Failure::CannotConnect(0)),
                };
            }
            Err(ureq::Error::HostNotFound) => return Err(Failure::NameNotFound(0)),
            Err(ureq::Error::Io(e)) if e.kind() == io::ErrorKind::InvalidData => {
                return Err(Failure::Certificate(0));
            }
            Err(ureq::Error::Tls(_) | ureq::Error::Rustls(_)) => {
                return Err(Failure::Certificate(0));
            }
            Err(ureq::Error::Io(_) | ureq::Error::ConnectionFailed | ureq::Error::Timeout(_)) => {
                return Err(Failure::CannotConnect(0));
            }
            Err(e) => return Err(Failure::Other(e.to_string())),
        };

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
        if status == 200
            && let Some(sink) = sink
        {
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

#[cfg(test)]
mod tests {
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::{TcpListener, TcpStream};
    use std::sync::Arc;
    use std::thread;

    use super::*;

    /// A pretend company proxy that does `answer` to every connection.
    fn behind_a_proxy(answer: impl Fn(TcpStream) + Send + 'static) -> Client {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let proxy = listener.local_addr().unwrap().to_string();
        thread::spawn(move || {
            for connection in listener.incoming() {
                let connection = connection.unwrap();
                // The CONNECT request, up to its empty line.
                let mut lines = BufReader::new(connection.try_clone().unwrap()).lines();
                while lines.next().is_some_and(|l| l.is_ok_and(|l| !l.is_empty())) {}
                answer(connection);
            }
        });
        Client { proxy: Some(proxy) }
    }

    fn says(answer: &'static str) -> impl Fn(TcpStream) {
        move |mut connection| {
            let _ = connection.write_all(answer.as_bytes());
        }
    }

    fn get(client: &Client) -> Result<Response, Failure> {
        client.get("vendor.example", "/app.exe", None)
    }

    #[test]
    fn a_proxy_that_wants_a_password() {
        let client = behind_a_proxy(says(
            "HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"x\"\r\nContent-Length: 0\r\n\r\n",
        ));
        assert_eq!(get(&client).unwrap().status, 407);
    }

    #[test]
    fn a_proxy_that_refuses_the_address() {
        let client = behind_a_proxy(says(
            "HTTP/1.1 403 Forbidden\r\nContent-Length: 7\r\n\r\nBlocked",
        ));
        assert_eq!(get(&client).unwrap().status, 403);
    }

    #[test]
    fn a_firewall_that_cuts_the_connection() {
        let client = behind_a_proxy(drop);
        let result = get(&client).map(|r| r.status);
        assert!(
            matches!(result, Err(Failure::CannotConnect(_))),
            "{result:?}"
        );
    }

    #[test]
    fn nothing_listens() {
        let free = TcpListener::bind("127.0.0.1:0")
            .unwrap()
            .local_addr()
            .unwrap();
        let client = Client {
            proxy: Some(free.to_string()),
        };
        assert!(matches!(get(&client), Err(Failure::CannotConnect(_))));
    }

    #[test]
    fn security_inspection_with_a_certificate_windows_does_not_trust() {
        let made = rcgen::generate_simple_self_signed(["vendor.example".to_owned()]).unwrap();
        let key = rustls::pki_types::PrivatePkcs8KeyDer::from(made.signing_key.serialize_der());
        let config = rustls::ServerConfig::builder_with_provider(Arc::new(
            rustls::crypto::aws_lc_rs::default_provider(),
        ))
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(vec![made.cert.der().clone()], key.into())
        .unwrap();
        let config = Arc::new(config);

        let client = behind_a_proxy(move |mut connection| {
            let _ = connection.write_all(b"HTTP/1.1 200 Connection established\r\n\r\n");
            let mut tls = rustls::ServerConnection::new(config.clone()).unwrap();
            // The client hangs up when it sees the certificate.
            let _ = rustls::Stream::new(&mut tls, &mut connection).read(&mut [0; 16]);
        });
        let result = get(&client).map(|r| r.status);
        assert!(matches!(result, Err(Failure::Certificate(_))), "{result:?}");
    }
}
