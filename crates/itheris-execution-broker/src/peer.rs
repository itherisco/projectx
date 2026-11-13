use std::io;
use tokio::net::UnixStream;

#[derive(Debug, Clone)]
pub struct PeerIdentity {
    pub uid: u32,
    pub gid: u32,
    pub pid: Option<i32>,
    pub principal: String,
}

pub fn peer_identity(stream: &UnixStream) -> io::Result<PeerIdentity> {
    let cred = stream.peer_cred()?;
    let uid = cred.uid();
    let gid = cred.gid();
    let pid = cred.pid();
    let principal = format!("unix:{}:{}", uid, gid);
    Ok(PeerIdentity { uid, gid, pid, principal })
}
