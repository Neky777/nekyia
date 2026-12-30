// No fetch interception or cached terminal screens.
self.addEventListener('push', event => {
  const ru = self.navigator.language.startsWith('ru')
  event.waitUntil(self.registration.showNotification('NEKYIA', {
    body: ru ? 'Есть обновление в проекте' : 'There’s an update in your project',
    tag: 'nekyia-update', icon: '/icon.png'
  }))
})
self.addEventListener('notificationclick', event => {
  event.notification.close()
  event.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true })
    .then(list => list.length ? list[0].focus() : self.clients.openWindow('/')))
})
