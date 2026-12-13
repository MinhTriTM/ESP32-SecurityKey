//! Ghi file bí mật an toàn, tương đương `tools/secureio.py` (SEC-2026-12-14-361).
//!
//! Mọi file chứa vật liệu khôi phục (entropy, share Shamir, bí mật đã ghép,
//! plaintext sau giải mã két, ảnh QR chứa bí mật) phải qua module này:
//! - ghi nguyên tử: file tạm cùng thư mục + rename thay thế,
//! - quyền 0600 trên Unix ngay từ lúc tạo file tạm (không phụ thuộc umask),
//! - từ chối đích là symlink (không ghi xuyên sang file khác),
//! - tự tạo thư mục cha.
//!
//! Windows: chmod/0600 không có nghĩa tương đương; file kế thừa ACL của thư
//! mục cha. Hãy ghi bí mật vào thư mục chỉ chủ sở hữu truy cập được.

use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

static COUNTER: AtomicU64 = AtomicU64::new(0);

fn refuse_symlink(dest: &Path) -> io::Result<()> {
    if let Ok(meta) = fs::symlink_metadata(dest) {
        if meta.file_type().is_symlink() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                format!("đích là symlink, từ chối ghi xuyên: {}", dest.display()),
            ));
        }
    }
    Ok(())
}

fn temp_path(dir: &Path) -> PathBuf {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let n = COUNTER.fetch_add(1, Ordering::Relaxed);
    dir.join(format!(".tmp-secret-{}-{nanos}-{n}", std::process::id()))
}

/// Ghi `data` ra `path` nguyên tử với quyền 0600 trên Unix.
/// Đích đã tồn tại (kể cả mode 0644) sẽ bị thay thế bằng file 0600 mới.
pub fn write_secret_file(path: &Path, data: &[u8]) -> io::Result<()> {
    refuse_symlink(path)?;
    let parent = match path.parent() {
        Some(p) if !p.as_os_str().is_empty() => p.to_path_buf(),
        _ => PathBuf::from("."),
    };
    fs::create_dir_all(&parent)?;
    // Kiểm lại sau khi tạo thư mục cha, phòng symlink vừa xuất hiện.
    refuse_symlink(path)?;

    let mut last_err: Option<io::Error> = None;
    for _ in 0..16 {
        let tmp = temp_path(&parent);
        let mut opts = OpenOptions::new();
        opts.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            opts.mode(0o600);
        }
        let mut file = match opts.open(&tmp) {
            Ok(f) => f,
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {
                last_err = Some(e);
                continue;
            }
            Err(e) => return Err(e),
        };
        let result = (|| -> io::Result<()> {
            file.write_all(data)?;
            file.sync_all()?;
            drop(file);
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                fs::set_permissions(&tmp, fs::Permissions::from_mode(0o600))?;
            }
            refuse_symlink(path)?;
            #[cfg(windows)]
            {
                // rename trên Windows không ghi đè file đích có sẵn.
                if path.exists() {
                    fs::remove_file(path)?;
                }
            }
            fs::rename(&tmp, path)
        })();
        match result {
            Ok(()) => return Ok(()),
            Err(e) => {
                let _ = fs::remove_file(&tmp);
                return Err(e);
            }
        }
    }
    Err(last_err.unwrap_or_else(|| io::Error::new(io::ErrorKind::AlreadyExists, "hết tên tạm")))
}

/// Siết quyền file bí mật đã ghi bởi thư viện khác (vd ảnh QR) về 0600.
/// Từ chối symlink để không chmod/ghi xuyên sang file đích của link.
pub fn restrict_secret_file(path: &Path) -> io::Result<()> {
    refuse_symlink(path)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(path, fs::Permissions::from_mode(0o600))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "esk-secureio-test-{}-{tag}-{}",
            std::process::id(),
            COUNTER.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn writes_content_and_creates_parents() {
        let dir = temp_dir("parents");
        let dest = dir.join("a/b/secret.bin");
        write_secret_file(&dest, b"bi mat").unwrap();
        assert_eq!(fs::read(&dest).unwrap(), b"bi mat");
        let leftovers: Vec<_> = fs::read_dir(dest.parent().unwrap())
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| e.file_name().to_string_lossy().starts_with(".tmp-secret-"))
            .collect();
        assert!(leftovers.is_empty(), "còn file tạm sau khi ghi");
        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn mode_is_0600_and_replaces_0644() {
        use std::os::unix::fs::PermissionsExt;
        let dir = temp_dir("mode");
        let dest = dir.join("secret.bin");
        fs::write(&dest, b"cu").unwrap();
        fs::set_permissions(&dest, fs::Permissions::from_mode(0o644)).unwrap();
        write_secret_file(&dest, b"moi").unwrap();
        assert_eq!(fs::read(&dest).unwrap(), b"moi");
        assert_eq!(fs::metadata(&dest).unwrap().permissions().mode() & 0o777, 0o600);
        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn symlink_destination_is_refused() {
        let dir = temp_dir("symlink");
        let target = dir.join("target.txt");
        fs::write(&target, b"goc").unwrap();
        let link = dir.join("link.bin");
        std::os::unix::fs::symlink(&target, &link).unwrap();
        assert!(write_secret_file(&link, b"bi mat").is_err());
        assert_eq!(fs::read(&target).unwrap(), b"goc", "không được ghi xuyên symlink");
        assert!(restrict_secret_file(&link).is_err());
        let _ = fs::remove_dir_all(&dir);
    }
}
