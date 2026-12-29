import { createContext } from 'react'
import type { AuthState } from '../types/auth'

export interface AuthContextValue extends AuthState {
  signIn: (email: string, password: string) => Promise<void>
  signOut: () => Promise<void>
  authError: string | null
  clearAuthError: () => void
}

export const AuthContext = createContext<AuthContextValue | null>(null)
