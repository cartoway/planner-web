// Clear body scroll-lock + orphaned backdrops when no .modal.show remains.
export function clearBootstrapModalLock (root = document) {
  if (root.querySelector('.modal.show')) return
  root.body?.classList.remove('modal-open')
  root.body?.style.removeProperty('overflow')
  root.body?.style.removeProperty('padding-right')
  root.querySelectorAll('.modal-backdrop').forEach((el) => el.remove())
}
