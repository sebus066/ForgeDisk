//! Accès direct au disque, sans cache : ce qu'on relit vient bien du disque.
use crate::Result;

/// Décalages et longueurs sont toujours des multiples de `block`.
pub trait Device {
    fn size(&self) -> u64;
    fn block(&self) -> usize;
    fn write_at(&mut self, data: &[u8], offset: u64) -> Result<()>;
    fn read_at(&mut self, data: &mut [u8], offset: u64) -> Result<()>;
    fn sync(&mut self) -> Result<()>;
}

/// Tampon aligné, exigé par les accès sans cache.
pub struct Aligned { pointer: *mut u8, layout: std::alloc::Layout }
unsafe impl Send for Aligned {}
impl Aligned {
    pub fn new(size: usize) -> Self {
        let layout = std::alloc::Layout::from_size_align(size, 16384).unwrap();
        let pointer = unsafe { std::alloc::alloc_zeroed(layout) };
        if pointer.is_null() { std::alloc::handle_alloc_error(layout) }
        Aligned { pointer, layout }
    }
}
impl Drop for Aligned { fn drop(&mut self) { unsafe { std::alloc::dealloc(self.pointer, self.layout) } } }
impl std::ops::Deref for Aligned {
    type Target = [u8];
    fn deref(&self) -> &[u8] { unsafe { std::slice::from_raw_parts(self.pointer, self.layout.size()) } }
}
impl std::ops::DerefMut for Aligned {
    fn deref_mut(&mut self) -> &mut [u8] { unsafe { std::slice::from_raw_parts_mut(self.pointer, self.layout.size()) } }
}
