const { GroupMembership, Group } = require('../models');
const logger = require('../utils/logger');
const redis = require('../config/redis');

/**
 * ═══════════════════════════════════════════════════════════
 * Group Authorization Middleware
 * Checks group membership and roles
 * ═══════════════════════════════════════════════════════════
 */

/**
 * Whether the request carries a verified PLATFORM admin (CA-token role 'admin'),
 * as opposed to a group-scoped admin. tokenAuth.attachRoleContext populates
 * req.userRoles/req.userRole from the CA token's `data.roles`. This mirrors the
 * shared requireAdmin() check (role === 'admin') without 403-ing non-admins, so
 * it can be used as an additive bypass alongside the group-scoped guards.
 * @param {Object} req - Express request
 * @returns {boolean}
 */
function isPlatformAdminRequest(req) {
  const roles = Array.isArray(req.userRoles)
    ? req.userRoles
    : (req.userRole ? [req.userRole] : []);
  return roles.includes('admin');
}

/**
 * Check if user is a member of the group.
 *
 * A verified platform admin (CA-token role 'admin') bypasses the membership
 * requirement WITHOUT a membership row: req.isPlatformAdmin is set and a
 * synthetic admin membership is attached so downstream requireGroupAdmin /
 * requireGroupRole guards pass. Route handlers must additionally forward
 * { isPlatformAdmin: req.isPlatformAdmin } to service methods that re-check
 * membership. Group-scoped behavior for normal users is unchanged.
 */
async function requireGroupMember(req, res, next) {
  try {
    const groupId = req.params.groupId || req.params.id;
    const userId = req.user?.id;

    if (!userId) {
      return res.status(401).json({
        error: 'UNAUTHORIZED',
        message: 'Authentication required'
      });
    }

    if (!groupId) {
      return res.status(400).json({
        error: 'INVALID_REQUEST',
        message: 'Group ID is required'
      });
    }

    // Platform-admin override: pass without a membership row.
    if (isPlatformAdminRequest(req)) {
      req.isPlatformAdmin = true;
      req.membership = {
        userId,
        groupId,
        role: 'admin',
        status: 'active',
        isPlatformAdmin: true
      };
      return next();
    }

    // Check cache first
    const cacheKey = `group:${groupId}:member:${userId}`;
    const cached = await redis.get(cacheKey);

    if (cached) {
      req.membership = JSON.parse(cached);
      return next();
    }

    // Check database
    const membership = await GroupMembership.findOne({
      where: {
        userId,
        groupId,
        status: 'active'
      }
    });

    if (!membership) {
      return res.status(403).json({
        error: 'NOT_GROUP_MEMBER',
        message: 'You must be a member of this group'
      });
    }

    // Cache membership for 5 minutes
    await redis.setex(cacheKey, 300, JSON.stringify(membership));

    req.membership = membership;
    next();
  } catch (error) {
    logger.error('Group membership check error:', error);
    return res.status(500).json({
      error: 'MEMBERSHIP_CHECK_ERROR',
      message: 'An error occurred while checking group membership'
    });
  }
}

/**
 * Check if user has a specific role in the group
 */
function requireGroupRole(roles) {
  const allowedRoles = Array.isArray(roles) ? roles : [roles];

  return async (req, res, next) => {
    try {
      if (!req.membership) {
        return res.status(403).json({
          error: 'NOT_GROUP_MEMBER',
          message: 'You must be a member of this group'
        });
      }

      const userRole = req.membership.role;

      if (!allowedRoles.includes(userRole)) {
        return res.status(403).json({
          error: 'INSUFFICIENT_ROLE',
          message: `Required role: ${allowedRoles.join(' or ')}. Your role: ${userRole}`,
          required: allowedRoles,
          actual: userRole
        });
      }

      next();
    } catch (error) {
      logger.error('Group role check error:', error);
      return res.status(500).json({
        error: 'ROLE_CHECK_ERROR',
        message: 'An error occurred while checking group role'
      });
    }
  };
}

/**
 * Check if user is an admin (owner or admin role)
 */
async function requireGroupAdmin(req, res, next) {
  try {
    // Platform-admin override (additive bypass for CA-token role 'admin').
    if (req.isPlatformAdmin || isPlatformAdminRequest(req)) {
      req.isPlatformAdmin = true;
      return next();
    }

    if (!req.membership) {
      return res.status(403).json({
        error: 'NOT_GROUP_MEMBER',
        message: 'You must be a member of this group'
      });
    }

    const userRole = req.membership.role;
    const adminRoles = ['owner', 'admin'];

    if (!adminRoles.includes(userRole)) {
      return res.status(403).json({
        error: 'ADMIN_REQUIRED',
        message: 'This action requires admin privileges',
        required: adminRoles,
        actual: userRole
      });
    }

    next();
  } catch (error) {
    logger.error('Group admin check error:', error);
    return res.status(500).json({
      error: 'ADMIN_CHECK_ERROR',
      message: 'An error occurred while checking admin privileges'
    });
  }
}

/**
 * Check if group exists and is active
 */
async function validateGroup(req, res, next) {
  try {
    const groupId = req.params.groupId || req.params.id;

    if (!groupId) {
      return res.status(400).json({
        error: 'INVALID_REQUEST',
        message: 'Group ID is required'
      });
    }

    // Check cache first
    const cacheKey = `group:${groupId}:info`;
    const cached = await redis.get(cacheKey);

    let group;
    if (cached) {
      group = JSON.parse(cached);
    } else {
      group = await Group.findByPk(groupId);

      if (group) {
        // Cache for 10 minutes
        await redis.setex(cacheKey, 600, JSON.stringify(group));
      }
    }

    if (!group) {
      return res.status(404).json({
        error: 'GROUP_NOT_FOUND',
        message: 'Group not found'
      });
    }

    if (!group.isActive) {
      return res.status(403).json({
        error: 'GROUP_INACTIVE',
        message: 'This group is not active'
      });
    }

    req.group = group;
    next();
  } catch (error) {
    logger.error('Group validation error:', error);
    return res.status(500).json({
      error: 'GROUP_VALIDATION_ERROR',
      message: 'An error occurred while validating group'
    });
  }
}

/**
 * Gate reads of a single group. Public groups, and unlisted ones (reachable by
 * anyone holding the link), are open; private groups need an active membership
 * or a platform admin. Use after optionalToken() and validateGroup.
 */
async function requireGroupAccess(req, res, next) {
  try {
    const group = req.group;

    if (!group) {
      return res.status(404).json({
        error: 'GROUP_NOT_FOUND',
        message: 'Group not found'
      });
    }

    if (group.visibility === 'public' || group.visibility === 'unlisted') {
      return next();
    }

    const userId = req.user?.id;
    if (!userId) {
      return res.status(401).json({
        error: 'UNAUTHORIZED',
        message: 'Authentication required for private groups'
      });
    }

    if (isPlatformAdminRequest(req)) {
      req.isPlatformAdmin = true;
      return next();
    }

    const groupId = group.id;
    const membership = await GroupMembership.findOne({
      where: {
        userId,
        groupId,
        status: 'active'
      }
    });

    if (!membership) {
      return res.status(403).json({
        error: 'ACCESS_DENIED',
        message: 'You do not have access to this group'
      });
    }

    req.membership = membership;
    next();
  } catch (error) {
    logger.error('Group access check error:', error);
    return res.status(500).json({
      error: 'ACCESS_CHECK_ERROR',
      message: 'An error occurred while checking group access'
    });
  }
}

module.exports = {
  requireGroupMember,
  requireGroupRole,
  requireGroupAdmin,
  validateGroup,
  requireGroupAccess,
  isPlatformAdminRequest
};
