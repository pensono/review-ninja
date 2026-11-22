import { describe, test } from '@e2e-dev/desktop';
import { expect } from 'e2e';

describe('file diff', { platforms: ['macos'] }, () => {
  // The launch arguments in e2e.config.ts open facebookarchive/flux#451.
  test('shows the whole file with its changes marked', async ({ app, agent, screen }) => {
    await app.open();

    await agent.act('open the changed file {file}', { params: { file: 'FluxContainer.js' } });

    // Line 127 is outside the lines GitHub's patch covers.
    await expect(screen.getByText('// Build the container class.')).toHaveAttribute('description', 'Line 127');
    await expect(
      screen.getByText('this._fluxContainerSubscriptions.setStores(getStores(props));'),
    ).toHaveAttribute('description', 'Removed line 134');
    await expect(
      screen.getByText('this._fluxContainerSubscriptions.setStores(getStores(props, context));'),
    ).toHaveAttribute('description', 'Added line 134');
  });
});
