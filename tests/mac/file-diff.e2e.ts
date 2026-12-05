import { describe, test } from '@e2e-dev/desktop';
import { expect } from 'e2e';

describe('file diff', { platforms: ['macos'] }, () => {
  // The launch arguments in e2e.config.ts open acme/widgets#1 against the local emulate GitHub server.
  test('shows the whole file with its changes marked', async ({ app, agent, screen }) => {
    await app.open();

    await agent.act('open the changed file {file}', { params: { file: 'WidgetContainer.js' } });

    // Line 13 is outside the lines GitHub's patch covers.
    await expect(screen.getByText('// Build the container class.')).toHaveAttribute('description', 'Line 13');
    await expect(
      screen.getByText('this._subscriptions.setStores(getStores(props));'),
    ).toHaveAttribute('description', 'Removed line 27');
    await expect(
      screen.getByText('this._subscriptions.setStores(getStores(props, context));'),
    ).toHaveAttribute('description', 'Added line 27');
  });
});
