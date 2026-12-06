// The storage service pulls in an ESM-only archiver; only decorators are tested here.
jest.mock('../../common/storage/storage.service', () => ({ StorageService: class StorageService {} }));

import { Reflector } from '@nestjs/core';
import { InfraController } from './infra.controller';
import { ApiKeyRole } from '../auth/entities/api-key.entity';
import { PUBLIC_KEY, REQUIRED_ROLE_KEY } from '../auth/decorators/auth.decorators';

describe('InfraController access control', () => {
  const reflector = new Reflector();
  const handlers = Object.getOwnPropertyNames(InfraController.prototype).filter(
    name => name !== 'constructor' && Reflect.hasMetadata('path', InfraController.prototype[name]),
  );

  it('exposes route handlers to check', () => {
    expect(handlers).toEqual(expect.arrayContaining(['requestRestart', 'importData', 'importStorage', 'exportData']));
  });

  it('requires the admin role on every non-public infrastructure route', () => {
    for (const name of handlers) {
      const handler = InfraController.prototype[name] as () => unknown;
      const isPublic = reflector.getAllAndOverride<boolean>(PUBLIC_KEY, [handler, InfraController]);
      const role = reflector.getAllAndOverride<ApiKeyRole>(REQUIRED_ROLE_KEY, [handler, InfraController]);
      if (!isPublic) expect({ name, role }).toEqual({ name, role: ApiKeyRole.ADMIN });
    }
  });

  it('keeps only the health probe public', () => {
    const publicHandlers = handlers.filter(name =>
      reflector.getAllAndOverride<boolean>(PUBLIC_KEY, [InfraController.prototype[name], InfraController]),
    );
    expect(publicHandlers).toEqual(['healthCheck']);
  });
});
