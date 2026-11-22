import { test } from '@e2e-dev/desktop';
import { expect } from 'e2e';

test('app opens', { platforms: ['macos'] }, async ({ app, screen }) => {
  await app.open();
  await expect(screen.getByRole('toolbar')).toBeVisible();
});
