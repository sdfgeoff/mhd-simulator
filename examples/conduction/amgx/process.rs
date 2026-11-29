//! Local binary protocol for the optional electrical AMG initial-guess process.
//! All words are native-endian. Both processes run on the same host.
use std::io::{self, ErrorKind, Read, Write};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};

const PROTOCOL: u32 = 0x4d484401;
const SOLVE: u32 = 1;
const UPDATE: u32 = 3;

pub(super) struct Predictor {
    process: Child,
}

impl Predictor {
    pub(super) fn start(header: [&[u8]; 3], cells: &[u8]) -> io::Result<Self> {
        let executable = std::env::var_os("MHD_CHARGE_PREDICTOR")
            .ok_or_else(|| io::Error::new(ErrorKind::NotFound, "missing predictor executable"))?;
        let config = std::env::var_os("MHD_CHARGE_CONFIG").ok_or_else(|| {
            io::Error::new(ErrorKind::NotFound, "missing predictor configuration")
        })?;
        let process = Command::new(executable)
            .arg(config)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()?;
        let mut predictor = Self { process };
        for data in header.into_iter().chain([cells]) {
            predictor.input().write_all(data)?;
        }
        if predictor.word()? != PROTOCOL {
            return Err(io::Error::new(
                ErrorKind::InvalidData,
                "incompatible electrical predictor protocol",
            ));
        }
        Ok(predictor)
    }

    fn input(&mut self) -> &mut ChildStdin {
        self.process
            .stdin
            .as_mut()
            .expect("predictor stdin was piped")
    }
    fn output(&mut self) -> &mut ChildStdout {
        self.process
            .stdout
            .as_mut()
            .expect("predictor stdout was piped")
    }
    fn word(&mut self) -> io::Result<u32> {
        let mut bytes = [0; 4];
        self.output().read_exact(&mut bytes)?;
        Ok(u32::from_ne_bytes(bytes))
    }

    /// Returns false when wetting beyond the reserved support needs a fresh hierarchy.
    pub(super) fn update(&mut self, changes: &[u8]) -> io::Result<bool> {
        let count = u32::try_from(changes.len() / 8).map_err(|_| {
            io::Error::new(ErrorKind::InvalidInput, "too many changed conductivities")
        })?;
        self.input().write_all(&UPDATE.to_ne_bytes())?;
        self.input().write_all(&count.to_ne_bytes())?;
        self.input().write_all(changes)?;
        match self.word()? {
            1 => Ok(true),
            2 => Ok(false),
            _ => Err(io::Error::new(
                ErrorKind::InvalidData,
                "invalid conductivity update acknowledgement",
            )),
        }
    }

    pub(super) fn solve(&mut self, residual: &mut [u8]) -> io::Result<u32> {
        self.input().write_all(&SOLVE.to_ne_bytes())?;
        self.input().write_all(residual)?;
        let iterations = self.word()?;
        self.output().read_exact(residual)?;
        if residual
            .chunks_exact(4)
            .any(|bytes| !f32::from_ne_bytes(bytes.try_into().unwrap()).is_finite())
        {
            return Err(io::Error::new(
                ErrorKind::InvalidData,
                "nonfinite electrical correction",
            ));
        }
        Ok(iterations)
    }
}

impl Drop for Predictor {
    fn drop(&mut self) {
        self.process.stdin.take();
        self.process.stdout.take();
        let _ = self.process.wait();
    }
}
