import { describe, test } from '@e2e-dev/web';
import { expect } from 'e2e';

describe('file diff', { platforms: ['web'] }, () => {
  test('shows the whole file with its changes marked', async ({ app, agent, screen }) => {
    await app.open('/facebookarchive/flux/pull/451');

    await agent.act('open the changed file {file}', { params: { file: 'FluxContainer.js' } });

    // Line 127 is outside the lines GitHub's patch covers.
    await expect(screen.getByRole('group', 'Line 127')).toContainText('// Build the container class.');
    await expect(screen.getByRole('group', 'Removed line 134')).toContainText(
      'this._fluxContainerSubscriptions.setStores(getStores(props));',
    );
    await expect(screen.getByRole('group', 'Added line 134')).toContainText(
      'this._fluxContainerSubscriptions.setStores(getStores(props, context));',
    );
  });
});
